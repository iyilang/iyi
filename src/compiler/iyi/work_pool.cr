module Iyi
  # A root of a walk on a `WorkPool`: read where it stands, as top-level
  # code or an initializer is, and never confused with a def the walk
  # reaches, though it may be one (a `finished` hook's expansion).
  class WalkRoot
    getter node : ASTNode

    def initialize(@node : ASTNode)
    end
  end

  # iyi: a walk of the typed program on threads of their own, where reading
  # one task finds the next: the defs a def calls, for the per-def passes
  # after typing (`UnsafeCheck`, `FixMissingTypes`).
  #
  # Each task, a root or anything a task found, runs once, on whichever
  # thread takes it, and what it answers is kept by the task. The order the
  # threads meet the tasks is the machine's choice, so nothing a caller
  # writes may depend on it: a worker only reads the program, and the
  # caller merges the answers afterwards, in an order of its own (the
  # serial walk's, replayed from the calls each task recorded).
  #
  # The threads are `Compiler#mt_run`'s: `Fiber::ExecutionContext::Isolated`,
  # each the only fiber on its thread, waiting on the operating system's lock
  # and condition variable as `ParseAhead` does. With one thread, or a
  # compiler built without them, the tasks run here, one after another,
  # through the same queue.
  #
  # `IYI_WALK_ORDER=last` makes each thread take the task found last rather
  # than the one found first: one thread then meets the tasks in another
  # order, which is how a check shows that no answer depends on the order
  # (bench/stale_reproducible.sh RG8).
  class WorkPool(T, R)
    @mutex = Thread::Mutex.new
    @wake = Thread::ConditionVariable.new
    @queue = Deque(T).new
    @seen : Set(T)
    @results : Hash(T, R)
    # Tasks taken and not yet answered.
    @busy = 0
    @failure : Exception? = nil
    @last_first : Bool

    # What *work* answers for each of *roots* and every task found from
    # them, by task. *work* is given the task and the index of the worker
    # running it (below *threads*, for state a worker keeps between its
    # tasks), and answers its result and the tasks it found.
    #
    # A task that raises stops the walk. Which task the threads meet first
    # is the machine's choice, so the walk is read again on one thread, in
    # the queue's order, and what that read raises is raised, as
    # `Compiler#mt_run` raises the first job's failure in the jobs' order:
    # two builds of one program have to say the same thing.
    def self.run(roots : Array(T), threads : Int32, &work : T, Int32 -> {R, Array(T)}) : Hash(T, R)
      threads = threads.clamp(1..)
      pool = new(roots)
      pool.run(threads, work)
      if failure = pool.failure
        if threads > 1
          again = new(roots)
          again.run(1, work)
          failure = again.failure || failure
        end
        raise failure
      end
      pool.results
    end

    protected getter failure : Exception?
    protected getter results : Hash(T, R)

    private def initialize(roots : Array(T))
      @seen = Set(T).new.compare_by_identity
      @results = Hash(T, R).new.compare_by_identity
      @last_first = ENV["IYI_WALK_ORDER"]? == "last"
      roots.each { |root| @queue << root if @seen.add?(root) }
    end

    protected def run(threads : Int32, work : T, Int32 -> {R, Array(T)}) : Nil
      {% if flag?(:without_mt) || !Fiber.has_constant?(:ExecutionContext) %}
        serve(work, 0)
      {% else %}
        if threads < 2
          serve(work, 0)
        else
          workers = Array.new(threads) do |index|
            Fiber::ExecutionContext::Isolated.new("walk-#{index}") { serve(work, index) }
          end
          workers.each &.wait
        end
      {% end %}
    end

    private def serve(work : T, Int32 -> {R, Array(T)}, worker : Int32) : Nil
      while task = take
        begin
          result, found = work.call(task, worker)
        rescue ex
          @mutex.synchronize do
            @failure ||= ex
            @queue.clear
            @busy -= 1
            @wake.broadcast
          end
          return
        end
        @mutex.synchronize do
          # After a failure nothing more is walked.
          unless @failure
            @results[task] = result
            found.each { |next_task| @queue << next_task if @seen.add?(next_task) }
          end
          @busy -= 1
          @wake.broadcast
        end
      end
    end

    # The next task, or nil once the queue is empty and nothing still
    # running can find more, or a task has failed.
    private def take : T?
      @mutex.synchronize do
        while @queue.empty? && @busy > 0 && @failure.nil?
          @wake.wait(@mutex)
        end
        return nil if @failure
        if task = (@last_first ? @queue.pop? : @queue.shift?)
          @busy += 1
        end
        task
      end
    end
  end
end
