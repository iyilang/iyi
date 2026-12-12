# iyi: the language server the editor talks to, which does not compile.
#
# `iyi` carries no collector (SPEC.md III.9): a compiler front end
# allocates for one program, answers, and lets the process exit hand the
# memory back. That is the right trade for a verb and the wrong one for a
# server, and the difference was measured, not guessed: forty edits and
# hovers on a ten-line file took one server from 87 MB to 1.6 GB, and a
# hundred and fifty `references` over `std/big` reached 19 GB, at which
# point the kernel killed it mid-session.
#
# So `iyi lsp` is two processes, and neither of them is asked to do
# something it is bad at:
#
#   the proxy (this file)  speaks the protocol, keeps open buffers and
#                          queues waiting frames; it never builds a program
#   the worker (`Server`)  compiles, answers, and is replaced; every byte
#                          it allocated goes back to the kernel when it
#                          exits, which is the same bargain `iyi build`
#                          makes
#
# A worker is retired when idle after its reported footprint has grown
# past the threshold, after `RETIRE_AFTER` turns where no footprint is
# available, or after `RETIRE_IDLE` of quiet. It is not retired while it
# owes a request or a fence. A successor adopts the dispatched buffer
# versions; warming the focused file is delayed until the wire is idle.
# One ordinary turn is admitted at a time. The queue and an individual
# compile do not have a fixed byte cap.
#
# This is the shape `iyi daemon` already uses for builds — analyse once,
# fork per build, let the child's exit do the freeing (IV.1d) — and the
# same reason: a process that must forget is easier to trust than a
# process that must remember to forget.
#
# Two properties fall out of the split, and both are worth as much as
# the memory:
#
#   * a front-end crash is one bad answer instead of a dead session. The
#     worker's death is reported to whoever was waiting, its successor
#     starts on the next request, and the person keeps typing.
#   * malformed frames still reach the worker, so protocol refusals come
#     from the same handler as they do for a direct worker.
require "json"
require "./text"
require "./reader"

{% if flag?(:linux) %}
  require "c/signal"

  lib LibC
    fun waitid(idtype : Int, id : UInt32, info : SiginfoT*, options : Int) : Int
  end
{% end %}

module Iyi::Lsp
  class Proxy
    # What a worker may cost before it is replaced, in resident
    # megabytes, as the worker itself reports it (`iyi/footprint`). The
    # number is measured, not chosen: one compile of a mid-sized module
    # costs a collector-free front end about 39 MB and never gives it
    # back, a fresh worker starts at about 90 MB, and replacing one
    # costs a fifth of a second. The threshold controls when a completed
    # worker turn is eligible for retirement; it is not a process-tree cap.
    RETIRE_FOOTPRINT = 512

    # How far past what it cost by its first answer a worker must have
    # grown before the bound above retires it: more than one compile of
    # a mid-sized module (39 MB). A module whose one compile costs the
    # bound by itself left every successor at the bound the moment it
    # answered, so each was retired after one question and the next paid
    # the whole compile again: std/acme's first compile reached 514 MB,
    # std/autocert's 527, and the cursor sweep over them took 620 to
    # 1,400 s on CI's runners where 22 s was its cost (jobs 134257615300,
    # 134616844992). A successor would cost the same, so replacing it buys
    # nothing; what it grows past that is what an edit costs, and that is
    # still bounded.
    RETIRE_GROWTH = 64

    # The bound where the worker cannot say what it costs (`Lsp.footprint`
    # answers 0): a count of requests, assuming the worst of each. Cruder
    # on purpose — a bound that is always there beats a measure that
    # sometimes is.
    RETIRE_AFTER = 24

    # Quiet on the wire before the successor is warmed. Long enough that
    # a typing burst is not interrupted, short enough that a coffee
    # leaves a fresh worker behind — and the replacement's first compile
    # is paid out of the silence rather than out of the next keystroke.
    RETIRE_IDLE = 2.seconds

    # IDs for proxy-originated requests are tracked by ownership, not by
    # prefix: a client may use any JSON-RPC string as its own request ID.
    PRIVATE_ID = "iyi/proxy:"

    # Retain either a parsed frame or its invalid wire bytes, never both.
    private record Frame, message : JSON::Any?, invalid : Bytes?, bytesize : Int32
    private record Packet, body : Bytes, kind : Symbol, method : String?, checkpoint : Bytes?

    # The proxy owns this edit until it grants the worker permission to
    # analyze it. After the grant, a death may have been caused by the
    # buffer and must not automatically compile it again.
    private class Verdict
      getter token : String, uri : String, version : Int64, recovery : Bool
      property ready = false
      property granted = false

      def initialize(@token : String, @uri : String, @version : Int64, @recovery : Bool)
      end
    end

    # One worker: the process, what it owes, and what it has cost.
    private class Worker
      getter process : Process
      getter outstanding = Set(String).new
      getter internal = Set(String).new
      property fence : String?
      property hydration = false
      property warm_after_hydration = false
      property active_method : String?
      property active_request : String?
      property interrupted_pull = false
      getter output = Channel(Packet?).new(64)
      property answered = 0
      # Resident megabytes, as it last said. Zero where the platform has
      # no cheap way to ask.
      property footprint = 0
      # What it had cost by the first answer it gave, as it said right
      # after: one compile of the file asked about, the floor any
      # successor would start from. Zero until then.
      property settled = 0
      property answered_once = false
      # Requests and buffer changes it has seen. A worker that has done
      # nothing is not worth replacing.
      property worked = 0
      # At most one turn is admitted between fences.
      property verdict : Verdict?

      def initialize(@process : Process)
      end

      def idle? : Bool
        @outstanding.empty? && @fence.nil?
      end

      # Has it cost enough to be worth the fifth of a second its
      # successor's first compile takes?
      def spent? : Bool
        return @answered >= RETIRE_AFTER if @footprint.zero?
        @footprint >= RETIRE_FOOTPRINT && @footprint >= @settled + RETIRE_GROWTH
      end
    end

    @worker : Worker?
    # uri => text, applied the same way the worker applies it.
    @documents = {} of String => String
    # The handshake, kept verbatim: a fresh worker is the same server
    # with the same client, so it is told what the client said.
    @initialize_frame : Bytes?
    @initialized_frame : Bytes?
    # The document the person is in, so a fresh worker is warmed on the
    # file the next question will be about.
    @focus : String?
    # A successor made on the memory bound whose warm-up waits for the
    # wire to go quiet (`retire`).
    @warm_pending = false

    # The version of each buffer as this proxy has applied it, and the
    # text of the last version a worker called clean.
    #
    # A successor inherits the buffers, and the buffers are not the
    # state its predecessor had: a cursor question in one that does not
    # compile is answered from the last program that did, and nothing
    # crossed the handover to build one from. The last *clean* text is
    # that thing, and the version is what makes it exact — a verdict can
    # arrive about a version the person has already typed past, and
    # pairing it with whatever the buffer holds now would hand over a
    # text that never compiled.
    @versions = {} of String => Int64
    @published_versions = {} of String => Int64
    @clean = {} of String => String
    # The focused buffer and its text when the last worker died, which
    # its successors are not warmed on (`warm`).
    @fatal : {String, String}?
    @shut_down = false
    # The client's `shutdown`, kept verbatim like the handshake and for
    # the same reason: the refusal of every request after it but `exit`
    # lives in the worker, and a successor never told of it answered as
    # if none had come. Kept after the frame is forwarded, as the
    # handshake is, so a worker this frame spawned is not also handed it.
    @shutdown_frame : Bytes?
    @running = true
    @private_id = 0
    @proxy_requests = Set(String).new
    @received_shutdown = false
    @received_exit = false
    @shutdown_pending : String?
    @death_check = Time.instant + RETIRE_IDLE
    getter exit_code = 0

    def initialize(@input : IO = STDIN, @output : IO = STDOUT)
      @self_exe = Process.executable_path || "iyi"
      @origin = IyiPath.origin
    end

    # Where this binary started, pinned at startup and handed to every
    # worker (`IyiPath::ORIGIN_VARIABLE`): a worker started a moment
    # before a rebuild unlinked the binary asked for its own path after,
    # found none, and every compile it ran answered "Missing executable
    # path to expand $ORIGIN path".
    @origin : String?

    # Editor → here. A fiber reads frames so the loop can also watch the
    # worker and the clock.
    @frames = Channel(Bytes?).new(64)
    # Worker → here, tagged with the worker it came from: a retired
    # worker's last words are not the current one's.
    @answers = Channel({Worker, Bytes?}).new(64)
    @dispatch_done = Channel(Nil).new(1)
    # Here → editor. One fiber writes, so a header cannot land inside a
    # body.
    @outbox = Channel(Bytes).new(64)
    @outbox_done = Channel(Nil).new(1)
    # Frames read off the wire while gathering a burst, waiting for
    # their turn, and whether the client's side has ended.
    @pending = Deque(Bytes).new
    @eof = false
    # A client's `workspace/diagnostic` in flight, by id: its params, and
    # the items answered so far by the workers that carried it (`pulled`).
    @pulls = {} of String => {JSON::Any?, Hash(String, JSON::Any)}
    # Ordinary frames are queued once, before their document state is
    # applied. Sideband replies and cancellations can pass this queue.
    @queued = Deque({Frame, String?, Bool}).new
    @queued_ids = Hash(String, Int32).new(0)
    @queued_foreground = 0
    @queued_cancels = Set(String).new
    @partial : {String, JSON::Any?, Hash(String, JSON::Any), Worker}?
    # Non-diagnostic frame waiting for a successor's hydration fence.
    # Diagnostic turns have exactly one owner in @recover_verdicts.
    @retry : {Bytes, JSON::Any?, Bool, Bool, String?}?
    @recover_verdicts = {} of String => Int64
    @recovery_spawn_attempted = false
    @hydrating = false
    @dispatch_pending = false
    @dispatch_key : String?

    def run : Nil
      spawn do
        begin
          while body = @outbox.receive?
            @output << "Content-Length: " << body.bytesize << "\r\n\r\n"
            @output.write body
            @output.flush
          end
        rescue IO::Error
        ensure
          @outbox_done.send(nil)
        end
      end
      frames = @frames
      Lsp.read_loop("lsp-stdin") do
        loop do
          body = read_frame(@input)
          frames.send body
          break unless body
        end
      end

      while @running
        if @eof
          # `absorb` may have read frames immediately before EOF. Record
          # their session controls without waiting for the worker backlog.
          if body = @pending.shift?
            accept(body)
            next
          end
          break
        end
        # Worker outputs get priority over another input burst: a footprint
        # and its fence must be observed before another turn is admitted.
        select
        when packet = @answers.receive
          receive_answer(packet)
          next
        else
        end
        # Input cannot postpone the death check indefinitely.
        if Time.instant >= @death_check
          @death_check = Time.instant + RETIRE_IDLE
          if (worker = @worker) && !worker.idle? && dead?(worker)
            bury(worker)
            next
          end
        end
        if @worker.try(&.fence).nil? && !@hydrating && !@dispatch_pending
          if retry = @retry
            @retry = nil
            retry_body, retry_id, retry_request, retry_fence, retry_method = retry
            @dispatch_key = retry_id.try(&.to_json) if retry_request
            @dispatch_pending = true
            spawn do
              post(retry_body, retry_id, retry_request, retry_fence, retry_method)
              @dispatch_done.send(nil)
            end
            next
          elsif recover_verdict
            next
          elsif @partial
            continue_partial
            next
          elsif !@queued.empty?
            dispatch_queued
            next
          end
        end
        if body = @pending.shift?
          accept(body)
          next
        end
        select
        when body = frames.receive
          if body
            accept(body)
          else
            @eof = true
          end
        when packet = @answers.receive
          receive_answer(packet)
        when @dispatch_done.receive
          @dispatch_pending = false
          grant_verdict(worker) if worker = @worker
        when timeout(RETIRE_IDLE)
          # A worker that owes something and has died without its pipe
          # closing: a process it started still holds that pipe (on
          # Windows every child inherits it), so no end of stream is
          # coming, and whoever waits on it is told now rather than
          # when that process ends (`dead?`).
          if (worker = @worker) && !worker.idle? && dead?(worker)
            bury(worker)
            next
          end
          # Nothing on either side for two seconds: the person is
          # reading. Spend it on a fresh worker rather than on their
          # next keystroke - or, when the last one was replaced on the
          # memory bound mid-traffic, on the warm-up that retirement
          # left for the quiet. Past `shutdown` there is no next
          # keystroke, and nothing is warmed or replaced (`retire`,
          # `@shutdown_frame`).
          if !@shut_down && !@dispatch_pending && (worker = @worker) && worker.idle?
            if @warm_pending
              @warm_pending = false
              # A successor that has worked since the memory bound made
              # it is replaced here too, rather than only warmed: warming
              # it kept every edit it had taken since, so how much a
              # pause handed back depended on where in the typing the
              # bound had landed - one edit earlier, from a slightly
              # larger prelude, and the session rested at 241 MB, then
              # 283, then 326, where it had rested at 198.
              worker.worked > 0 ? retire : warm(worker)
            elsif worker.worked > 0
              retire
            end
          end
        end
      end
    ensure
      @running = false
      if worker = @worker
        @worker = nil
        stop(worker)
      end
      if @eof && @received_exit && @received_shutdown && (key = @shutdown_pending)
        @shutdown_pending = nil
        # The client closed its input after the ordered controls, but
        # may still be reading the shutdown response from stdout.
        select
        when @outbox.send(shutdown_reply(key))
        when timeout(250.milliseconds)
        end
      end
      @outbox.close
      select
      when @outbox_done.receive
      when timeout(250.milliseconds)
      end
    end

    # ── The editor's frames ──────────────────────────────────────────────

    private def receive_answer(packet : {Worker, Bytes?}) : Nil
      worker, body = packet
      return unless worker.same?(@worker)
      body ? answer(worker, body) : bury(worker)
    end

    private def accept(body : Bytes) : Nil
      frame = decode_frame(body)
      table = frame.message.try(&.as_h?)
      method = table.try(&.["method"]?).try(&.as_s?)
      id = table.try(&.["id"]?)
      @recovery_spawn_attempted = false
      if method && (method == "iyi/adopt" || method.starts_with?("iyi/proxy/"))
        refuse_private(id) if id
        return
      end
      if table && id && (table.has_key?("result") || table.has_key?("error"))
        return if @proxy_requests.delete(id.to_json)
        @worker.try { |worker| write_frame(worker, wire(frame), :sideband) }
        return
      end
      if method == "shutdown" && id
        @received_shutdown = true
        @shutdown_pending = id.to_json
      elsif method == "exit"
        @received_exit = true
        @exit_code = @received_shutdown ? 0 : 1
      end
      if method == "$/cancelRequest" &&
         (cancel_id = table.try(&.["params"]?).try(&.as_h?).try(&.["id"]?))
        key = cancel_id.to_json
        if @dispatch_key == key || @queued_ids.has_key?(key) ||
           @partial.try(&.[0]) == key || @retry.try(&.[1]).try(&.to_json) == key
          @queued_cancels << key
        elsif (worker = @worker) && worker.outstanding.includes?(key)
          write_frame(worker, wire(frame), :sideband)
        end
        return
      end
      key = id.try(&.to_json)
      foreground = method != "workspace/diagnostic"
      @queued << {frame, key, foreground}
      @queued_ids[key] += 1 if key
      @queued_foreground += 1 if foreground
      if ENV["IYI_LSP_MEMORY_TRACE"]?
        pending_bytes = @queued.sum { |queued| queued[0].bytesize }
        STDERR.puts "lsp-admission event=queued pending=#{@queued.size} pending_bytes=#{pending_bytes}"
      end
      interrupt_pull(worker) if foreground && (worker = @worker)
    end

    private def interrupt_pull(worker : Worker) : Nil
      return unless worker.active_method == "workspace/diagnostic" && !worker.interrupted_pull
      worker.interrupted_pull = true
      write_frame(worker, %({"jsonrpc":"2.0","method":"iyi/proxy/foreground"}).to_slice, :sideband)
    end

    private def shift_queued : Frame?
      return unless entry = @queued.shift?
      frame, key, foreground = entry
      if key
        @queued_ids[key] -= 1
        @queued_ids.delete(key) if @queued_ids[key] == 0
      end
      @queued_foreground -= 1 if foreground
      frame
    end

    # Retry only an edit whose worker did not receive an analysis grant.
    # Hydration adopts the latest snapshot, so recovery uses full text.
    private def recover_verdict : Bool
      return false if @shut_down || @recover_verdicts.empty?
      @recover_verdicts.each do |uri, version|
        if @versions[uri]? != version || @published_versions[uri]? == version || !@documents.has_key?(uri)
          @recover_verdicts.delete(uri)
          next
        end
        unless @worker
          return false if @recovery_spawn_attempted
          @recovery_spawn_attempted = true
          return false unless worker = spawn_worker
          @worker = worker
          hand_over(worker, false)
          return true
        end
        text = @documents[uri]
        @recover_verdicts.delete(uri)
        @dispatch_pending = true
        spawn do
          post(full_change(uri, text, version), nil, true, true,
            "textDocument/didChange", {uri, version}, true)
          @dispatch_done.send(nil)
        end
        return true
      end
      false
    end

    # A memory-yielded pull must continue on another worker. An
    # asynchronous verb can pin this generation, in which case the
    # client gets the diagnostic protocol's retrigger response.
    private def continue_partial : Nil
      return unless partial = @partial
      key, params, judged, origin = partial
      if @queued_cancels.delete(key)
        @partial = nil
        cancelled(key)
      elsif @queued_foreground > 0
        @partial = nil
        retrigger(key)
      elsif (worker = @worker) && worker.same?(origin)
        if worker.idle?
          retire(warm_now: false)
          return unless worker.same?(@worker)
        end
        @partial = nil
        retrigger(key)
      else
        @partial = nil
        @pulls[key] = {params, judged}
        @dispatch_key = key
        @dispatch_pending = true
        spawn do
          post(continued_pull(key, params, judged), JSON.parse(key), method: "workspace/diagnostic")
          @dispatch_done.send(nil)
        end
      end
    end

    private def dispatch_queued : Nil
      return unless frame = shift_queued
      id = frame.message.try(&.as_h?).try(&.["id"]?)
      key = id.try(&.to_json)
      @dispatch_key = key
      if key && @queued_cancels.delete(key)
        @dispatch_key = nil
        cancelled(key)
        return
      end
      @dispatch_pending = true
      spawn do
        dispatch(frame)
        @dispatch_done.send(nil)
      end
    end

    private def cancelled(key : String) : Nil
      @shutdown_pending = nil if @shutdown_pending == key
      @outbox.send(JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id" { json.raw key }
          json.field "error" do
            json.object do
              json.field "code", -32800
              json.field "message", "the client cancelled the request"
            end
          end
        end
      end.to_slice)
    end

    private def retrigger(key : String) : Nil
      @outbox.send(JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id" { json.raw key }
          json.field "error" do
            json.object do
              json.field "code", -32802
              json.field "message", "the server stopped the workspace pull to answer what was waiting"
              json.field "data" { json.object { json.field "retriggerRequest", true } }
            end
          end
        end
      end.to_slice)
    end

    private def dispatch(frame : Frame) : Nil
      table = frame.message.try(&.as_h?)
      method = table.try(&.["method"]?).try(&.as_s?)
      params = table.try(&.["params"]?)
      id = table.try(&.["id"]?)

      # The proxy reads what it has to keep and nothing else. Every
      # frame still reaches the worker below, so a method this case
      # does not name is not a method this proxy has to know — and a
      # frame of the wrong shape is kept by nobody here and refused by
      # the worker. These were read as the protocol spells them, and any
      # other shape raised outside every rescue: a didOpen with no text
      # ("Missing hash key"), a didSave whose params were a string
      # ("Expected Hash"), a didChange with no contentChanges each ended
      # the session with exit 1, where the worker alone had survived
      # them all.
      case method
      when "initialize", "initialized"
        # Kept for a successor to be handed, and kept *after* the frame
        # is forwarded (below): a worker spawned by this very frame must
        # not also be handed a replay of it.
      when "textDocument/didOpen"
        document = params.try(&.as_h?).try(&.["textDocument"]?).try(&.as_h?)
        if document && (uri = document["uri"]?.try(&.as_s?)) &&
           (text = document["text"]?.try(&.as_s?))
          @documents[uri] = text
          @versions[uri] = document["version"]?.try(&.as_i64?) || 0_i64
          @published_versions.delete(uri)
          @recover_verdicts.delete(uri)
          @focus = uri
          opened = uri
        end
      when "textDocument/didChange"
        if params && (uri = uri_of(params)) && (first = changes_of(params))
          text = @documents[uri]? || ""
          changes = [] of JSON::Any
          first.each do |change|
            text = Text.apply(text, change)
            changes << change
          end
          # A typing burst is one compile. The worker coalesces its own
          # queue, but it can only coalesce what it has been given, and
          # the proxy is what hands it over — so the burst is gathered
          # here, where the client's stream arrives, and leaves as one
          # frame carrying every change in order. Six keystrokes are six
          # ranges and one verdict, as they were before this proxy
          # existed.
          newest = params
          loop do
            if @queued.empty?
              absorb
              while pending = @pending.shift?
                accept(pending)
              end
            end
            break unless queued = @queued.first?
            other = queued[0].message.try(&.as_h?)
            break unless other && other["method"]?.try(&.as_s?) == "textDocument/didChange"
            # One of the wrong shape ends the burst, and reaches the
            # worker on its own, as it came.
            break unless (other_params = other["params"]?) && uri_of(other_params) == uri &&
                         (more = changes_of(other_params))
            shift_queued
            newest = other_params
            more.each do |change|
              text = Text.apply(text, change)
              changes << change
            end
          end
          @focus = uri
          # Posted before the buffer here takes the change. A frame that
          # finds no worker spawns one and hands it `@documents` with
          # `iyi/adopt`, and then the change itself: taken here first,
          # the successor adopted a buffer that already held it and
          # applied it again - after a worker's death, `ab` with one `c`
          # typed after it was `abcc` to the worker and `abc` to the
          # editor, and every later answer was about a text nobody had.
          # A didOpen carries its whole text and can be applied twice; a
          # didChange cannot.
          version = newest.dig?("textDocument", "version").try(&.as_i64?) ||
                    (@versions[uri]? || 0_i64) + 1
          post(one_change(uri, version, changes), nil, method: method,
            verdict: @initialize_frame ? {uri, version} : nil)
          @documents[uri] = text
          @versions[uri] = version
          @published_versions.delete(uri)
          if deferred = @retry
            # An untracked change deferred through hydration also needs
            # a replacement, since adoption may have taken this snapshot.
            @retry = {full_change(uri, text, version), deferred[1], deferred[2],
                      deferred[3], deferred[4]}
          end
          return
        end
      when "textDocument/didSave"
        # Params of the wrong shape name no file, and the focus stays.
        @focus = uri_of(params) || @focus
      when "textDocument/didClose"
        if uri = uri_of(params)
          @documents.delete(uri)
          # iyi: the version and the last clean text go with the buffer.
          # Kept, a session that opened and closed files held the clean
          # text of every one it ever opened, and a reopened buffer that
          # did not compile was handed to a successor seeded with the
          # text from before it was closed.
          @versions.delete(uri)
          @published_versions.delete(uri)
          @recover_verdicts.delete(uri)
          @clean.delete(uri)
          @focus = nil if @focus == uri
        end
      when "workspace/diagnostic"
        # Kept to be carried on in a successor where this worker stops at
        # its bound (`pulled`).
        @pulls[id.to_json] = {params, {} of String => JSON::Any} if id && !id.raw.nil?
      when "shutdown"
        @shut_down = true
      when "exit"
        # The protocol's own rule: 0 after a `shutdown`, 1 for an `exit`
        # that skipped it. The worker is told too, so it exits for the
        # same reason rather than because a pipe closed.
        @exit_code = @shut_down ? 0 : 1
        post(wire(frame), id, fence: false, method: method) if @worker
        @running = false if @retry.nil?
        return
      end

      # Anything that is not an answer may be owed one, and its id is
      # registered so the worker's reply is let through. A frame with an
      # id and no method is usually the client answering the *server* —
      # but it is also how a client asks something malformed, and that
      # gets the protocol's refusal rather than silence. `result` or
      # `error` is what tells the two apart.
      body = wire(frame)
      verdict = opened.try { |uri| @initialize_frame ? {uri, @versions[uri]} : nil }
      post(body, id, method: method, verdict: verdict)

      case method
      when "initialize" then @initialize_frame = body
      when "initialized"
        @initialized_frame = body
        watch_files
      end
    end

    # iyi: asks the client to say when a file a verdict reads changes on
    # disk, where it can be asked (dynamic registration, LSP 3.17). A
    # module an open buffer imports changes under it - `git checkout`, a
    # rename, another process's write - and without the notification an
    # editor that only listens kept the verdict the buffer last had.
    # Asked here and once: a worker is replaced mid-session and handed the
    # handshake again, and each successor registering would leave the
    # client a watcher per worker.
    private def watch_files : Nil
      frame = @initialize_frame
      return unless frame
      dynamic = parse(frame).try(&.dig?("params", "capabilities", "workspace", "didChangeWatchedFiles", "dynamicRegistration")).try(&.as_bool?)
      return unless dynamic
      id = private_id
      @proxy_requests << id.to_json
      @outbox.send(JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id", id
          json.field "method", "client/registerCapability"
          json.field "params" do
            json.object do
              json.field "registrations" do
                json.array do
                  json.object do
                    json.field "id", "iyi/watched-files"
                    json.field "method", "workspace/didChangeWatchedFiles"
                    json.field "registerOptions" do
                      json.object do
                        json.field "watchers" do
                          json.array do
                            {"**/*.iyi", "**/iyi.mod", "**/iyi.sum"}.each do |glob|
                              json.object { json.field "globPattern", glob }
                            end
                          end
                        end
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end.to_slice)
    end

    # Take whatever the client has already sent, so a burst can be seen
    # as a burst. The millisecond is the server's own trick and it is
    # here for the same reason: the reader rides a fiber, and a purely
    # non-blocking look at the channel finds it empty because that fiber
    # has not had a turn yet. At a thousandth of a compile it does not
    # show, and without it every keystroke is its own verdict.
    private def absorb : Nil
      return if @eof
      frames = @frames
      select
      when body = frames.receive
        if body
          @pending << body
        else
          @eof = true
        end
      when timeout(1.millisecond)
      end
      loop do
        select
        when body = frames.receive
          if body
            @pending << body
          else
            @eof = true
          end
        else
          break
        end
      end
    end

    # The `textDocument.uri` a notification names, or nil where its
    # params are the wrong shape to have one.
    private def uri_of(params : JSON::Any?) : String?
      params.try(&.as_h?).try(&.["textDocument"]?).try(&.as_h?).try(&.["uri"]?).try(&.as_s?)
    end

    # A didChange's `contentChanges`, or nil where they are not a list.
    private def changes_of(params : JSON::Any?) : Array(JSON::Any)?
      params.try(&.as_h?).try(&.["contentChanges"]?).try(&.as_a?)
    end

    # One `didChange` carrying a burst's changes in order, addressed to
    # the version the last of them named. The ranges stay ranges: the
    # worker applies them exactly as it would have applied the frames
    # they came in.
    private def one_change(uri : String, version : Int64, changes : Array(JSON::Any)) : Bytes
      JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "method", "textDocument/didChange"
          json.field "params" do
            json.object do
              json.field "textDocument" do
                json.object do
                  json.field "uri", uri
                  json.field "version", version
                end
              end
              json.field "contentChanges" do
                json.array { changes.each(&.to_json(json)) }
              end
            end
          end
        end
      end.to_slice
    end

    # A deferred change follows an adoption of the resulting buffer.
    # Its full text and version make that replay idempotent.
    private def full_change(uri : String, text : String, version : Int64) : Bytes
      JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "method", "textDocument/didChange"
          json.field "params" do
            json.object do
              json.field "textDocument" do
                json.object do
                  json.field "uri", uri
                  json.field "version", version
                end
              end
              json.field "contentChanges" do
                json.array { json.object { json.field "text", text } }
              end
            end
          end
        end
      end.to_slice
    end

    # Hand a frame to the worker, spawning one if the last is gone. A
    # request's id is registered first: an answer nobody is waiting for
    # is dropped, which is what makes a replayed handshake invisible to
    # the client. Only the client's *requests* are registered — a frame
    # with an id and no method is the client answering the server, and
    # registering that id would leave the worker for ever busy and so
    # never retired.
    private def post(body : Bytes, id : JSON::Any?, request : Bool = true, fence : Bool = true,
                     method : String? = nil, verdict : {String, Int64}? = nil,
                     recovery : Bool = false) : Nil
      return unless @running
      key = request ? id.try(&.to_json) : nil
      if key && @queued_cancels.delete(key)
        @dispatch_key = nil
        @pulls.delete(key)
        @shut_down = false if method == "shutdown"
        cancelled(key)
        return
      end
      worker = @worker
      if worker && dead?(worker)
        # Let the stdout reader hand over replies it has already read
        # before claiming this generation and closing its pipes.
        Fiber.yield
        loop do
          select
          when packet = @answers.receive
            receive_answer(packet)
          else
            break
          end
        end
        if verdict
          bury(worker)
          defer_verdict(verdict, recovery)
        else
          claimed = bury(worker, retry: body, id: id, request: request, fence: fence, method: method)
          @retry = {body, id, request, fence, method} unless claimed
        end
        @dispatch_key = nil
        return
      end
      unless worker
        unless worker = spawn_worker
          if id && request
            @pulls.delete(id.to_json)
            unstartable(id)
          elsif verdict
            defer_verdict(verdict, true)
          end
          @shutdown_frame = body if method == "shutdown"
          @dispatch_key = nil
          return
        end
        @worker = worker
        if @initialize_frame
          # A diagnostic turn is recovered as a full replacement after
          # hydration; other frames retain their original retry path.
          if verdict
            defer_verdict(verdict, recovery)
          else
            @retry = {body, id, request, fence, method}
          end
          @dispatch_key = nil
          hand_over(worker, false)
          return
        end
      end
      if key && @queued_cancels.delete(key)
        @dispatch_key = nil
        @pulls.delete(key)
        @shut_down = false if method == "shutdown"
        cancelled(key)
        return
      end
      unless worker.same?(@worker)
        if verdict
          defer_verdict(verdict, recovery)
        else
          @retry = {body, id, request, fence, method}
        end
        @dispatch_key = nil
        return
      end
      worker.outstanding << key if key
      checkpoint = if verdict
                     obligation = Verdict.new(private_id, verdict[0], verdict[1], recovery)
                     worker.verdict = obligation
                     checkpoint_frame("iyi/proxy/checkpoint", obligation)
                   end
      worker.active_method = method
      worker.active_request = key
      worker.interrupted_pull = false
      worker.worked += 1
      unless write_frame(worker, body, :turn, method, checkpoint)
        if verdict
          bury(worker)
        else
          bury(worker, retry: body, id: id, request: request, fence: fence, method: method)
        end
        @dispatch_key = nil
        return
      end
      unless worker.same?(@worker)
        @dispatch_key = nil
        return
      end
      @shutdown_frame = body if method == "shutdown"
      if key && @queued_cancels.delete(key) && worker.outstanding.includes?(key)
        write_frame(worker, cancel_frame(key), :sideband)
      end
      @dispatch_key = nil
      unless fence
        @running = false
        return
      end
      fence_worker(worker)
      interrupt_pull(worker) if @queued_foreground > 0
    end

    private def defer_verdict(verdict : {String, Int64}, recovery : Bool) : Nil
      @recover_verdicts[verdict[0]] = verdict[1]
      # A failed recovery stays owed, but waits for the next real input
      # instead of repeatedly starting an unavailable worker.
      @recovery_spawn_attempted = recovery
    end

    private def checkpoint_frame(method : String, verdict : Verdict) : Bytes
      JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "method", method
          json.field "params" do
            json.object do
              json.field "token", verdict.token
              json.field "uri", verdict.uri
              json.field "version", verdict.version
            end
          end
        end
      end.to_slice
    end

    private def grant_verdict(worker : Worker) : Nil
      return if @dispatch_pending || !worker.same?(@worker)
      return unless verdict = worker.verdict
      return unless verdict.ready && !verdict.granted
      return unless @versions[verdict.uri]? == verdict.version && @documents.has_key?(verdict.uri)
      # The grant can enable a fatal compile as soon as it is queued.
      verdict.granted = true
      frame = checkpoint_frame("iyi/proxy/diagnosticGrant", verdict)
      # Keep the event loop free to receive writer failure even when its
      # output queue is full of frames the waiting worker must drain.
      spawn do
        @answers.send({worker, nil}) unless write_frame(worker, frame, :grant)
      end
    end

    private def fence_worker(worker : Worker) : Nil
      token = private_id
      worker.fence = token
      frame = JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "method", "iyi/proxy/fence"
          json.field "params" { json.object { json.field "token", token } }
        end
      end
      write_frame(worker, frame.to_slice, :fence)
    end

    # ── The worker's frames ──────────────────────────────────────────────

    private def answer(worker : Worker, body : Bytes) : Nil
      table = parse(body).try(&.as_h?)
      if table && (method = table["method"]?.try(&.as_s?)) && method.starts_with?("iyi/proxy/")
        params = table["params"]?.try(&.as_h?)
        if method == "iyi/proxy/fenceAck"
          token = params.try(&.["token"]?).try(&.as_s?)
          fenced(worker, token) if token && worker.fence == token
        elsif method == "iyi/proxy/diagnosticReady" && (verdict = worker.verdict) &&
              params.try(&.["token"]?).try(&.as_s?) == verdict.token &&
              params.try(&.["uri"]?).try(&.as_s?) == verdict.uri &&
              params.try(&.["version"]?).try(&.as_i64?) == verdict.version
          verdict.ready = true
          grant_verdict(worker)
        end
        return
      end

      # The worker saying what it has cost. Not LSP and not the client's
      # business: it is the retirement signal, and it stops here.
      if table && table["method"]?.try(&.as_s?) == "iyi/footprint"
        worker.footprint = table["params"]["megabytes"].as_i
        # The worker says what it cost after it has written its answer,
        # so the first word after its first answer is what that answer's
        # compile cost. A replayed handshake is answered to nobody and
        # does not count (`hand_over`).
        if worker.settled.zero? && worker.active_method.in?("textDocument/didOpen", "textDocument/didChange", "textDocument/diagnostic")
          worker.settled = worker.footprint
        end
        return
      end

      unless table && (id = table["id"]?) && (table.has_key?("result") || table.has_key?("error"))
        # A notification — diagnostics, progress, a log line — or a
        # request the server is making of the client. Whoever the worker
        # is, the client hears it.
        #
        # A clean verdict is also the one thing that says a text
        # compiled, and the successor needs one to answer a cursor
        # question in a buffer that has stopped compiling. Taken only
        # where the version it names is the version this proxy holds:
        # a verdict about a version already typed past says nothing
        # about what the buffer is now. See `@clean`.
        if table && table["method"]?.try(&.as_s?) == "textDocument/publishDiagnostics" &&
           (params = table["params"]?) &&
           (uri = params["uri"]?.try(&.as_s?)) &&
           params["diagnostics"]?.try(&.as_a?).try(&.empty?) &&
           params["version"]?.try(&.as_i64?) == @versions[uri]? &&
           (held = @documents[uri]?)
          @clean[uri] = held
        end
        if table && table["method"]?.try(&.as_s?) == "textDocument/publishDiagnostics" &&
           (params = table["params"]?) && (uri = params["uri"]?.try(&.as_s?)) &&
           (version = params["version"]?.try(&.as_i64?))
          @published_versions[uri] = version if @documents.has_key?(uri)
          @recover_verdicts.delete(uri) if @recover_verdicts[uri]? == version
        end
        if table && table["method"]?.try(&.as_s?) == "textDocument/publishDiagnostics" &&
           (verdict = worker.verdict) && verdict.granted &&
           table["params"]?.try(&.["uri"]?).try(&.as_s?) == verdict.uri &&
           table["params"]?.try(&.["version"]?).try(&.as_i64?) == verdict.version
          worker.verdict = nil
        end
        @outbox.send body
        return
      end

      # An answer carrying `id: null` is the protocol's shape for "the id
      # was inside the frame I could not parse" (-32700). Nobody can be
      # waiting on an id that was never read, and the client is waiting
      # all the same, so it goes through: the rule below is about ids,
      # and this is the absence of one.
      if id.raw.nil?
        if worker.outstanding.delete("null") && @shutdown_pending == "null"
          @shutdown_pending = nil
        end
        @outbox.send body
        return
      end

      key = id.to_json
      waited = worker.outstanding.delete(key)
      @shutdown_pending = nil if @shutdown_pending == key && waited
      internal = worker.internal.delete(key)
      if waited && (pull = @pulls.delete(key))
        return unless merged = pulled(worker, key, pull, table, body)
        body = merged
      end
      # An answer to a question the client did not ask: the proxy's own
      # warm-up, or a replayed `initialize` whose answer the client
      # already has. Dropping it is the whole trick that lets a worker be
      # replaced mid-session — the client's stream is the stream it would
      # have had from one process that never died.
      if waited && !internal
        # Completed turns, rather than answers alone, drive the fallback.
        @outbox.send body
      end
    end

    private def fenced(worker : Worker, token : String) : Nil
      if ENV["IYI_LSP_MEMORY_TRACE"]?
        kind = worker.hydration ? "replay" : "turn"
        STDERR.puts "lsp-admission event=fence worker=#{worker.process.pid} kind=#{kind} id=#{token.to_json} pending=#{@queued.size}"
      end
      worker.fence = nil
      worker.verdict = nil
      hydrated = worker.hydration
      @hydrating = false
      unless worker.hydration
        worker.answered += 1
        worker.answered_once = true unless worker.active_method.in?("initialize", "initialized")
        if worker.answered_once && worker.settled.zero? && worker.footprint > 0
          worker.settled = worker.footprint
        end
      end
      worker.active_method = nil
      worker.active_request = nil
      worker.hydration = false
      if hydrated && worker.warm_after_hydration && @warm_pending &&
         @queued.empty? && @pending.empty? && @partial.nil? && @retry.nil? &&
         @recover_verdicts.empty? && !@dispatch_pending && !@eof
        select
        when incoming = @frames.receive
          if incoming
            accept(incoming)
          else
            @eof = true
          end
        else
          @warm_pending = false
          warm(worker)
        end
      end
      worker.warm_after_hydration = false
      retire(warm_now: false) if worker.idle? && worker.spent?
    end

    # The answer to a client's workspace pull, from every worker that
    # carried it: the items this one judged added to the ones before it.
    # Nil where the pull goes on in a successor - this worker stopped at
    # its bound (`iyi/partial`) with nothing else in flight, and is
    # retired here. Each successor is handed the ids judged so far, and
    # answers those files `unchanged`, which the client has never had:
    # the full item from the worker that judged them is the one kept.
    private def pulled(worker : Worker, key : String, pull : {JSON::Any?, Hash(String, JSON::Any)},
                       table : Hash(String, JSON::Any), body : Bytes) : Bytes?
      params, judged = pull
      result = table["result"]?.try(&.as_h?)
      items = result.try(&.["items"]?).try(&.as_a?)
      # A refusal, a cancel, a retrigger: as it came.
      return body unless result && items
      items.each do |item|
        next unless (fields = item.as_h?) && (uri = fields["uri"]?.try(&.as_s?))
        next if judged[uri]?.try(&.["kind"]?).try(&.as_s?) == "full"
        judged[uri] = item
      end
      if result["iyi/partial"]?.try(&.as_bool?)
        @partial = {key, params, judged, worker}
        return
      end
      JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id" { json.raw key }
          json.field "result" do
            json.object do
              json.field "items" do
                json.array { judged.each_value(&.to_json(json)) }
              end
            end
          end
        end
      end.to_slice
    end

    # The client's pull again, as the client sent it, with the files
    # judged so far among the ids it already holds.
    private def continued_pull(key : String, params : JSON::Any?, judged : Hash(String, JSON::Any)) : Bytes
      fields = params.try(&.as_h?)
      JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id" { json.raw key }
          json.field "method", "workspace/diagnostic"
          json.field "params" do
            json.object do
              fields.try &.each do |name, value|
                json.field(name) { value.to_json(json) } unless name == "previousResultIds"
              end
              json.field "previousResultIds" do
                json.array do
                  fields.try(&.["previousResultIds"]?).try(&.as_a?).try &.each(&.to_json(json))
                  judged.each do |uri, item|
                    next unless item["kind"]?.try(&.as_s?) == "full" && (value = item["resultId"]?)
                    json.object do
                      json.field "uri", uri
                      json.field "value" { value.to_json(json) }
                    end
                  end
                end
              end
            end
          end
        end
      end.to_slice
    end

    # A worker's stdout closed, or its process ended with the pipe still
    # open (`dead?`). Whoever was waiting is told by the code the
    # protocol has for "the server broke", because the alternative is a
    # client waiting forever for a process that no longer exists. A frame
    # the dead worker never read (*retry*) goes to its successor as it
    # came, a client's answer to a server request still unregistered.
    private def bury(worker : Worker, retry : Bytes? = nil, id : JSON::Any? = nil,
                     request : Bool = true, fence : Bool = true, method : String? = nil) : Bool
      return false unless worker.same?(@worker)

      # Claim this generation and detach all of its obligations before
      # closing a pipe or waiting, either of which may yield to a fiber.
      @worker = nil
      @hydrating = false
      failed = @retry
      @retry = retry ? {retry, id, request, fence, method} : nil
      if (verdict = worker.verdict) && !verdict.granted
        defer_verdict({verdict.uri, verdict.version}, verdict.recovery)
      end
      worker.verdict = nil
      partial = @partial
      @partial = nil
      owed = Set(String).new
      worker.outstanding.each { |key| owed << key unless worker.internal.includes?(key) }
      if failed
        owed << failed[1].not_nil!.to_json if failed[2] && failed[1]
      end
      owed << partial[0] if partial
      owed.delete(id.to_json) if retry && id && request
      if (focus = @focus) && (held = @documents[focus]?)
        @fatal = {focus, held}
      end
      worker.output.close
      worker.process.input.try(&.close) rescue nil
      (worker.process.terminate unless worker.process.terminated?) rescue nil
      status = worker.process.wait rescue nil
      if ENV["IYI_LSP_MEMORY_TRACE"]? && status
        STDERR.puts "lsp-admission event=worker-exit worker=#{worker.process.pid}"
      end
      owed.each do |key|
        @queued_cancels.delete(key)
        refuse(key, status)
      end
      true
    end

    # Probe a Linux child without reaping it. `Process#terminated?` uses
    # kill(pid, 0), which also says a zombie exists until SIGCHLD runs.
    # A successful WNOWAIT check leaves its status to Process#wait.
    private def dead?(worker : Worker) : Bool
      {% if flag?(:linux) %}
        # Linux writes a 128-byte siginfo_t; some target bindings expose
        # a smaller structure, so supply a zeroed, aligned full buffer.
        storage = StaticArray(UInt64, 16).new(0_u64)
        info = pointerof(storage).as(LibC::SiginfoT*)
        # P_PID, WNOHANG | WEXITED | WNOWAIT.
        checked = LibC.waitid(1, worker.process.pid.to_u32, info, 0x01000005)
        return info.value.si_signo != 0 if checked == 0
      {% end %}
      worker.process.terminated?
    end

    # ── Retirement ───────────────────────────────────────────────────────

    # Replace the worker. Only ever called with nothing in flight, so
    # nothing is interrupted and nothing is lost: the successor is handed
    # the buffers and asked for the focused file's verdict, which is the
    # state its predecessor had.
    #
    # The successor is started *before* the predecessor is stopped, and
    # a failure to start is a retirement that does not happen rather than
    # a session that ends. That is not hypothetical: rebuilding `iyi`
    # unlinks the binary under the running server, which the session gate
    # does on purpose, and a retirement a second later would otherwise
    # have taken the editor down with an exception where before there was
    # one warm process that needed nothing from the disk.
    #
    # A retirement on the memory bound happens between two requests, with
    # the next one likely already on the wire: its successor is handed the
    # buffers now and warmed at the next quiet (`@warm_pending`), because
    # a warm-up sent first is a compile the next request waits behind -
    # 0.8 s for an unchanged workspace pull that compiles nothing.
    #
    # Past `shutdown` nothing is retired: there is no keystroke left to
    # save a compile for. The refusal of every request but `exit` lives in
    # the worker, and the successor was not told (`@shutdown_frame`): a
    # hover right after `shutdown` was -32600, the same hover after a 3.5 s
    # pause was answered in full by a fresh worker.
    private def retire(warm_now : Bool = true) : Nil
      return if @shut_down
      return unless old = @worker
      if ENV["IYI_LSP_MEMORY_TRACE"]?
        STDERR.puts "lsp-memory-event time_unix_ms=#{Time.utc.to_unix_ms} pid=#{Process.pid} event=retire_start old_pid=#{old.process.pid} reported_peak_mib=#{old.footprint} warm_now=#{warm_now}"
        STDERR.flush
      end
      unless successor = spawn_worker
        if ENV["IYI_LSP_MEMORY_TRACE"]?
          STDERR.puts "lsp-memory-event time_unix_ms=#{Time.utc.to_unix_ms} pid=#{Process.pid} event=retire_spawn_failed old_pid=#{old.process.pid}"
          STDERR.flush
        end
        return
      end
      if ENV["IYI_LSP_MEMORY_TRACE"]?
        STDERR.puts "lsp-memory-event time_unix_ms=#{Time.utc.to_unix_ms} pid=#{Process.pid} event=retire_spawned old_pid=#{old.process.pid} new_pid=#{successor.process.pid}"
        STDERR.flush
      end
      @worker = successor
      stop(old)
      if ENV["IYI_LSP_MEMORY_TRACE"]?
        STDERR.puts "lsp-memory-event time_unix_ms=#{Time.utc.to_unix_ms} pid=#{Process.pid} event=retire_stopped old_pid=#{old.process.pid} new_pid=#{successor.process.pid}"
        STDERR.flush
      end
      hand_over(successor, warm_now)
    end

    # A worker, or nil if this binary can no longer be started.
    private def spawn_worker : Worker?
      process = Process.new(
        @self_exe,
        ["lsp", "--worker"],
        env: @origin.try { |origin| {IyiPath::ORIGIN_VARIABLE => origin} },
        input: Process::Redirect::Pipe,
        output: Process::Redirect::Pipe,
        error: Process::Redirect::Inherit,
      )
      worker = Worker.new(process)
      answers = @answers
      # The parent end of this pipe is overlapped on Windows, so an
      # ordinary fiber can use the proxy's event loop.
      spawn do
        while packet = worker.output.receive?
          begin
            io = process.input.not_nil!
            # Enqueue the marker and its turn as one packet so a
            # sideband frame cannot take ownership of the checkpoint.
            if checkpoint = packet.checkpoint
              if ENV["IYI_LSP_MEMORY_TRACE"]?
                STDERR.puts "lsp-admission event=write-start worker=#{worker.process.pid} kind=checkpoint method=iyi/proxy/checkpoint"
              end
              io << "Content-Length: " << checkpoint.bytesize << "\r\n\r\n"
              io.write checkpoint
            end
            if ENV["IYI_LSP_MEMORY_TRACE"]?
              method = packet.method || parse(packet.body).try(&.as_h?).try(&.["method"]?).try(&.as_s?)
              STDERR.puts "lsp-admission event=write-start worker=#{worker.process.pid} kind=#{packet.kind} method=#{method}"
            end
            io << "Content-Length: " << packet.body.bytesize << "\r\n\r\n"
            io.write packet.body
            io.flush
          rescue IO::Error
            answers.send({worker, nil})
            break
          end
        end
      end
      output = process.output.not_nil!
      spawn do
        loop do
          body = read_frame(output)
          answers.send({worker, body})
          break unless body
        end
      end
      worker
    rescue File::Error | IO::Error | RuntimeError
      nil
    end

    # The handshake, then the buffers, then the file the person is in.
    # The replayed frames are answered to nobody: their ids are not
    # outstanding, so `answer` drops them.
    private def hand_over(worker : Worker, warm_now : Bool = true) : Nil
      if frame = @initialize_frame
        write_frame(worker, frame, :replay)
      end
      if frame = @initialized_frame
        write_frame(worker, frame, :replay)
      end
      # A successor started past `shutdown` - its predecessor died, and
      # the next request needs someone to refuse it - is told the session
      # is over, and that is all it is told. Without it a request after a
      # dead worker's `shutdown` was answered as if none had come.
      if frame = @shutdown_frame
        write_frame(worker, frame, :replay)
        worker.hydration = true
        @hydrating = true
        fence_worker(worker)
        return
      end
      adopt(worker)
      @warm_pending = !@focus.nil?
      worker.warm_after_hydration = warm_now
      worker.hydration = true
      @hydrating = true
      fence_worker(worker)
    end

    # Hand over the open buffers without asking for a verdict. A replayed
    # `didOpen` would publish diagnostics the client already has, once
    # per open file; `iyi/adopt` is the same state with no answers.
    private def adopt(worker : Worker) : Nil
      return if @documents.empty?
      frame = JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "method", "iyi/adopt"
          json.field "params" do
            json.object do
              json.field "documents" do
                json.array do
                  @documents.each do |uri, text|
                    json.object do
                      json.field "uri", uri
                      json.field "text", text
                      if version = @versions[uri]?
                        json.field "version", version
                      end
                      # The last text a verdict called clean, where the
                      # buffer has stopped compiling since. It is what a
                      # cursor question in one is answered from, and the
                      # successor has no other way to get it.
                      if (clean = @clean[uri]?) && clean != text
                        json.field "clean", clean
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
      write_frame(worker, frame.to_slice, :replay)
    end

    # The one compile retirement costs, paid while the wire is quiet
    # rather than on the next keystroke. Its answer is dropped.
    private def warm(worker : Worker) : Nil
      return unless uri = @focus
      # Not the text a worker died holding (`bury`): the warm-up is an
      # answer nobody asked for, and the request behind it was the one
      # refused. An edit makes it a text no worker has died on.
      return if (fatal = @fatal) && fatal[0] == uri && @documents[uri]? == fatal[1]
      key = private_id
      worker.outstanding << key.to_json
      worker.internal << key.to_json
      frame = JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id", key
          json.field "method", "textDocument/diagnostic"
          json.field "params" do
            json.object do
              json.field "textDocument" do
                json.object { json.field "uri", uri }
              end
            end
          end
        end
      end
      write_frame(worker, frame.to_slice)
      fence_worker(worker)
    end

    private def private_id : String
      @private_id += 1
      "#{PRIVATE_ID}#{@private_id}"
    end

    # ── Transport ────────────────────────────────────────────────────────

    # The body of one frame, or nil at end of stream. Headers beyond the
    # length are dropped: the frame this proxy writes carries the length
    # the body has, which is the only header the protocol reads.
    private def read_frame(io : IO) : Bytes?
      length = nil
      while line = io.gets(chomp: false)
        line = line.chomp
        break if line.empty? && length
        next if line.empty?
        if line.starts_with?("Content-Length:")
          length = line.split(':')[1]?.try(&.strip.to_i?)
        end
      end
      return nil unless length
      return nil if length < 0 || length > 64 * 1024 * 1024
      body = Bytes.new(length)
      io.read_fully(body)
      body
    rescue IO::Error
      nil
    end

    private def write_frame(worker : Worker, body : Bytes, kind : Symbol = :turn,
                            method : String? = nil, checkpoint : Bytes? = nil) : Bool
      worker.output.send(Packet.new(body, kind, method, checkpoint))
      true
    rescue Channel::ClosedError
      false
    end

    private def parse(body : Bytes) : JSON::Any?
      JSON.parse(IO::Memory.new(body, false))
    rescue
      nil
    end

    private def decode_frame(body : Bytes) : Frame
      message = parse(body)
      if message.nil? && (mended = Text.mend(body))
        body = mended
        message = parse(body)
      end
      Frame.new(message, message ? nil : body, body.bytesize)
    end

    private def wire(frame : Frame) : Bytes
      frame.message.try(&.to_json.to_slice) || frame.invalid.not_nil!
    end

    private def cancel_frame(key : String) : Bytes
      JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "method", "$/cancelRequest"
          json.field "params" { json.object { json.field("id") { json.raw key } } }
        end
      end.to_slice
    end

    private def shutdown_reply(key : String) : Bytes
      JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id" { json.raw key }
          json.field "result" { json.null }
        end
      end.to_slice
    end

    private def refuse_private(id : JSON::Any) : Nil
      @outbox.send(JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id" { id.to_json(json) }
          json.field "error" do
            json.object do
              json.field "code", -32601
              json.field "message", "method not found"
            end
          end
        end
      end.to_slice)
    end

    # What a client waiting on a dead worker is told. The status is in
    # the message because "the server broke" without a signal number is
    # a bug report nobody can act on.
    private def refuse(key : String, status : Process::Status?) : Nil
      @shutdown_pending = nil if @shutdown_pending == key
      @pulls.delete(key)
      how =
        if status.nil?
          "it is gone"
        elsif status.normal_exit?
          "it exited with #{status.exit_code}"
        else
          "it was killed by signal #{status.exit_reason}"
        end
      frame = JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id" { json.raw key }
          json.field "error" do
            json.object do
              json.field "code", -32603
              json.field "message", "the compile this request ran in did not survive it: #{how}. " \
                                    "The session continues; ask again."
            end
          end
        end
      end
      @outbox.send frame.to_slice
    end

    # And what it is told when there is nothing left to start. Rebuilding
    # `iyi` unlinks the binary a running session started from; the warm
    # worker survives that, a successor cannot be born from it, and this
    # is the honest answer for the window in between. Restoring the
    # binary is all it takes: the next request spawns again.
    private def unstartable(id : JSON::Any) : Nil
      @shutdown_pending = nil if @shutdown_pending == id.to_json
      frame = JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id" { id.to_json(json) }
          json.field "error" do
            json.object do
              json.field "code", -32603
              json.field "message", "the compiler this server runs to answer is not there: " \
                                    "#{@self_exe} could not be started. The session is still " \
                                    "here; put the binary back and ask again."
            end
          end
        end
      end
      @outbox.send frame.to_slice
    end

    private def stop(worker : Worker) : Nil
      worker.output.close
      worker.process.input.try(&.close) rescue nil
      worker.process.terminate rescue nil
      worker.process.wait rescue nil
    end
  end
end
