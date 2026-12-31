# iyi: `iyi mcp` — the compiler as a toolbox on the Model Context
# Protocol.
#
# The LSP is the editor's protocol; MCP is the agent harness's. Every
# verb this server exposes already exists and already speaks JSON —
# `check -f json`, `fix --json`, `mod context --json`, `test --json` —
# so the server is deliberately a shell: each tool call runs this same
# binary with those arguments and hands the output back untouched. No
# second implementation, no drift: what an agent gets over MCP is
# byte-for-byte what a shell would have gotten, minus the shell.
#
# Transport is MCP's stdio shape: one JSON-RPC message per line, both
# directions. The subset served is the whole of what a tool server
# needs — `initialize`, `tools/list`, `tools/call`, `ping` — and
# nothing speculative.
require "json"

class Iyi::Command
  private def mcp
    # iyi: this used to look at `options.first?` alone and serve whatever
    # it did not recognise, so `iyi mcp --nonesuch` reached the read loop
    # and the agent harness on the other end got a server it never
    # configured. `--help` and `-h` are the whole of this command line.
    if unknown = options.find { |option| !option.in?("--help", "-h") }
      abort! "mcp takes no arguments but --help, and '#{unknown}' is one", :USAGE_ERROR
    end

    unless options.empty?
      puts <<-USAGE
        Usage: #{Command.program_name} mcp

        Serve the compiler's verbs as Model Context Protocol tools over
        stdin/stdout, one JSON-RPC message per line. Point an agent
        harness at it; there is nothing to configure.

        Tools: check (front-end verdict with suggested edits), fix
        (apply them), context (a file's grounding pack), test (run
        tests, optionally only those an edit can reach), doc (what can
        be called) and guide (the language guide).
        USAGE
      exit
    end

    while line = STDIN.gets
      next if line.blank?
      message =
        begin
          JSON.parse(line)
        rescue JSON::ParseException
          STDOUT.puts %({"jsonrpc": "2.0", "id": null, "error": {"code": -32700, "message": "parse error"}})
          STDOUT.flush
          next
        end

      # A line that parses and is not an object - a batch array, `42`, a
      # string - is not a request. Every field below is read with `[]?`,
      # which raises on what is not an object, so each of these killed the
      # server with "Expected Hash for #[]?(key : String), not
      # Array(JSON::Any)" and "you've found a bug". MCP sends no batches
      # since 2025-06-18, so one is refused like any other non-object.
      unless message.as_h?
        STDOUT.puts %({"jsonrpc": "2.0", "id": null, "error": {"code": -32600, "message": "invalid request: #{message.as_a? ? "a batch is not served; send one message per line" : "a message is a JSON object"}"}})
        STDOUT.flush
        next
      end

      id = message["id"]?
      method = message["method"]?.try(&.as_s?)

      # A request with no `method` is not a method that is missing: it is
      # not a request. JSON-RPC has a code for each and they mean
      # different things to a client - -32601 says "ask for something
      # else", -32600 says "what you sent is not a request at all".
      if method.nil? && id
        STDOUT.puts %({"jsonrpc": "2.0", "id": #{id.to_json}, "error": {"code": -32600, "message": "invalid request: no method"}})
        STDOUT.flush
        next
      end

      # `params`, and a tool call's `arguments`, are objects when they are
      # there at all (JSON-RPC 2.0 §4.2); one that is not an object, an
      # array or a number, was dug into and killed the server the same way.
      params = message["params"]?
      arguments = params.try(&.as_h?).try(&.["arguments"]?)
      if (params && !params.as_h?) || (method == "tools/call" && arguments && !arguments.as_h?)
        if id
          STDOUT.puts %({"jsonrpc": "2.0", "id": #{id.to_json}, "error": {"code": -32602, "message": "invalid params: #{params.try(&.as_h?) ? "arguments" : "params"} is an object when it is given"}})
          STDOUT.flush
        end
        next
      end

      case method
      when "initialize"
        respond_mcp(id) do |json|
          json.field "protocolVersion", message.dig?("params", "protocolVersion").try(&.as_s?) || "2025-06-18"
          json.field "capabilities" do
            json.object do
              json.field "tools" do
                json.object { json.field "listChanged", false }
              end
            end
          end
          json.field "serverInfo" do
            json.object do
              json.field "name", "iyi"
              json.field "version", Iyi::Config.iyi_version
            end
          end
        end
      when "notifications/initialized", "notifications/cancelled"
        # Notifications carry no id and want no answer.
      when "ping"
        respond_mcp(id) { }
      when "tools/list"
        respond_mcp(id) do |json|
          json.field "tools" do
            # The catalogue is written pretty for the reader below; the
            # wire is one message per line, so it travels compact.
            json.raw JSON.parse(MCP_TOOLS).to_json
          end
        end
      when "tools/call"
        # A call with no `name` came back "unknown tool: " - a sentence
        # about a tool whose name is nothing, which reads as a tool this
        # server has and the caller misspelled. What is missing is the
        # field, so the field is what it says.
        name = message.dig?("params", "name").try(&.as_s?)
        if name.nil? || name.empty?
          mcp_tool_error(id, "tools/call needs a name: #{mcp_tool_names.join(", ")}")
          next
        end
        arguments = message.dig?("params", "arguments")
        mcp_call(id, name, arguments)
      when "exit", "shutdown"
        break
      else
        # A notification we do not serve is silence; a request is told so.
        if id
          STDOUT.puts %({"jsonrpc": "2.0", "id": #{id.to_json}, "error": {"code": -32601, "message": "method not found"}})
          STDOUT.flush
        end
      end
    end
  end

  # The catalogue, verbatim JSON: six tools, each one existing verb.
  # Schemas are the arguments those verbs already take — nothing here
  # exists only over the wire.
  MCP_TOOLS = <<-JSON
    [
      {
        "name": "check",
        "description": "Type-check an iyi file without producing anything. Returns [] when clean, else the compiler's errors as data: file, line, column, size, message, the SPEC sections cited, and suggested_edit (exact replacement span) when the compiler knows the fix.",
        "inputSchema": {
          "type": "object",
          "properties": {"file": {"type": "string", "description": "path to the .iyi file"}},
          "required": ["file"]
        }
      },
      {
        "name": "fix",
        "description": "Apply the compiler's own did-you-mean edits to a file, recompiling after each, until clean or an error carries no edit. Returns the edits applied and whether the file ended clean; when the remaining error lives in another file of the program, `cause` names that file and position, and that is the file to call this on next.",
        "inputSchema": {
          "type": "object",
          "properties": {"file": {"type": "string", "description": "path to the .iyi file"}},
          "required": ["file"]
        }
      },
      {
        "name": "context",
        "description": "The grounding pack for an iyi file: every import's exported surface as data (signatures, docs, interface_hash), read from source without compiling the file itself. What an agent should read before editing.",
        "inputSchema": {
          "type": "object",
          "properties": {"file": {"type": "string", "description": "path to the .iyi file"}},
          "required": ["file"]
        }
      },
      {
        "name": "test",
        "description": "Run *_test.iyi programs: exit 0 is a pass, and each named case's verdict comes back as data. Optionally pass affected=[changed files] to run only the tests whose transitive import closure reaches a change - the selection is exact, computed by parsing - and run=TEXT to run only the named cases whose name holds TEXT.",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": {"type": "string", "description": "directory or test file (default: .)"},
            "affected": {"type": "array", "items": {"type": "string"}, "description": "files that changed; only tests that can reach them run"},
            "cached": {"type": "boolean", "description": "reuse test receipts when code and environment have not changed"},
            "run": {"type": "string", "description": "text a named case's name holds; the other named cases do not run"},
            "reaching": {"type": "string", "description": "Type#method, Type.method or module/path::name: list the tests whose program reaches it, running none"}
          }
        }
      },
      {
        "name": "doc",
        "description": "What can be called: a module's exported surface (functions, types, methods, impls, with their doc comments, no bodies) from a .iyi file or a .iyimod artifact, or a type of the prelude by name - `String`, `Array`, `Hash`, `Float64`, `Program` - the same way. Text.",
        "inputSchema": {
          "type": "object",
          "properties": {"target": {"type": "string", "description": "path to a .iyi module or .iyimod artifact, a prelude type's name, or `prelude` for the list of them"}},
          "required": ["target"]
        }
      },
      {
        "name": "guide",
        "description": "The language guide, offline: one page per topic (start, syntax, types, errors, modules, tests, concurrency, unsafe, std, from-ruby-crystal, tools, skill). With no topic, the list. Every example in it compiles. Text.",
        "inputSchema": {
          "type": "object",
          "properties": {"topic": {"type": "string", "description": "a topic from the list"}},
          "required": []
        }
      }
    ]
    JSON

  # The names, read from the catalogue above: a list typed twice is a
  # list that goes out of date once.
  private def mcp_tool_names : Array(String)
    JSON.parse(MCP_TOOLS).as_a.compact_map { |tool| tool["name"]?.try(&.as_s?) }
  end

  private def mcp_call(id, name : String, arguments : JSON::Any?) : Nil
    file = arguments.try(&.dig?("file")).try(&.as_s?)

    args =
      case name
      when "check"
        return mcp_tool_error(id, "check needs a file") unless file
        ["check", "-f", "json", file]
      when "fix"
        return mcp_tool_error(id, "fix needs a file") unless file
        ["fix", "--json", file]
      when "context"
        return mcp_tool_error(id, "context needs a file") unless file
        ["mod", "context", "--json", file]
      when "test"
        built = ["test", "--json"]
        if arguments.try(&.dig?("cached")).try(&.as_bool?)
          built << "--cached"
        end
        arguments.try(&.dig?("affected")).try(&.as_a?).try &.each do |changed|
          if path = changed.as_s?
            built << "--affected" << path
          end
        end
        if only = arguments.try(&.dig?("run")).try(&.as_s?)
          built << "--run" << only
        end
        if reaching = arguments.try(&.dig?("reaching")).try(&.as_s?)
          built << "--list" << "--reaching" << reaching
        end
        if path = arguments.try(&.dig?("path")).try(&.as_s?)
          built << path
        end
        built
      when "doc"
        target = arguments.try(&.dig?("target")).try(&.as_s?)
        return mcp_tool_error(id, "doc needs a target: a .iyi module, a .iyimod artifact, or a prelude type's name") unless target
        ["doc", target]
      when "guide"
        topic = arguments.try(&.dig?("topic")).try(&.as_s?)
        topic ? ["guide", topic] : ["guide"]
      else
        # With the catalogue, because a caller that guessed a name wrong
        # has no other way to learn the six from an error, and the list
        # is six words long.
        return mcp_tool_error(id, "unknown tool: #{name}. This server has #{mcp_tool_names.join(", ")}")
      end

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(Process.executable_path.not_nil!, args, output: stdout, error: stderr)

    # `check` answers on stderr (errors are errors) and says nothing when
    # clean; every other verb answers on stdout. An empty clean check
    # becomes `[]` so the caller always receives JSON.
    text = stdout.to_s
    text = stderr.to_s if text.blank?
    text = "[]" if text.blank? && name == "check"
    text = "(exit #{status.exit_code}, no output)" if text.blank?

    # iyi: `isError` was the constant `false`, so a tool that could not
    # answer said it had. A missing file, a directory, bytes that are not
    # text and an unknown prelude type all came back as success envelopes
    # whose text began with "Error:" — and an agent branches on this flag;
    # that is what it is for.
    #
    # The exit code cannot decide it alone: `check` exits 1 when the file
    # has diagnostics and `test` exits 1 when a test fails, and both of
    # those are *answers*. So the question asked here is whether the tool
    # produced the shape it promises. The four JSON tools have answered
    # when their output parses as JSON — diagnostics, a fix record, a
    # context pack, a test report — and have refused when it is a sentence.
    # `check -f json` refuses in JSON too, so that a caller of the verb
    # always parses what it gets: a file that is not there, or bytes that
    # are not text, is a frame with no line (`Command#json_message_frame`),
    # and a verdict about the code places at least one of its frames.
    # `doc` and `guide` promise text, so for them the exit code is the answer.
    answered =
      if name.in?("doc", "guide")
        status.success?
      else
        begin
          parsed = JSON.parse(text)
          frames = parsed.as_a? if name == "check"
          !frames || frames.empty? || frames.any? { |frame| frame["line"]?.try(&.as_i?) }
        rescue JSON::ParseException
          false
        end
      end

    respond_mcp(id) do |json|
      json.field "content" do
        json.array do
          json.object do
            json.field "type", "text"
            json.field "text", text
          end
        end
      end
      json.field "isError", !answered
    end
  end

  private def mcp_tool_error(id, message : String) : Nil
    respond_mcp(id) do |json|
      json.field "content" do
        json.array do
          json.object do
            json.field "type", "text"
            json.field "text", message
          end
        end
      end
      json.field "isError", true
    end
  end

  private def respond_mcp(id, &) : Nil
    return unless id
    STDOUT.puts(JSON.build do |json|
      json.object do
        json.field "jsonrpc", "2.0"
        json.field "id" { id.to_json(json) }
        json.field "result" do
          json.object do
            yield json
          end
        end
      end
    end)
    STDOUT.flush
  end
end
