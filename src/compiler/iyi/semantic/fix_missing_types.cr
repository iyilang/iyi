require "../semantic"

# Gives what typing left untyped - a def nothing typed the body of, a block
# never yielded to, a proc literal or pointer whose body never answered -
# the type `NoReturn`, walking every def the program reaches once.
#
# iyi: the walk is read on the walk's threads first (`WorkPool`), each def
# on its own, recording the defs it calls and the nodes it may type, in
# order; then the types are written here, in the order one thread walking
# depth first writes them, by replaying what was read. Reading writes
# nothing, so the threads see the program as typing left it. A write that
# can reach beyond its node - one whose node something observes, or that
# is an argument of a call, which may then be typed again and call new
# defs - would make what was read stale, so a def that may make one, and
# every def that reaches such a def, is walked here as it always was, and
# once one has been made the rest of the walk is too.
class Iyi::FixMissingTypes < Iyi::Visitor
  alias Task = Def | WalkRoot
  # What reading a def or a root met, in order: each def it calls, and each
  # node whose type it may write.
  alias Event = Def | Block | ProcLiteral | ProcPointer

  # One read: its events, and whether a write it may make can reach beyond
  # its node (*risky*).
  class Read
    getter events : Array(Event)
    property? risky : Bool

    def initialize(@events : Array(Event), @risky : Bool)
    end
  end

  @program : Program
  @fixed : Set(Def)
  # A worker's, while it reads a task.
  @events = [] of Event
  @found = [] of Task
  @risky = false
  # The replay's: what was read, and whether a write has reached beyond
  # its node, so that nothing read can be trusted any more.
  @read : Hash(Task, Read)?
  @dirty = false

  # Fixes the missing types under each of *roots*, in order, reading on
  # *threads* threads.
  def self.run(program : Program, roots : Array(ASTNode), threads : Int32) : Nil
    tasks = roots.map { |root| WalkRoot.new(root).as(Task) }
    threads = threads.clamp(1..)
    workers = Array.new(threads) { new(program) }
    read = WorkPool(Task, Read).run(tasks, threads) { |task, worker| workers[worker].read(task) }
    spread_risk(read)
    fixer = new(program, read)
    tasks.each { |task| fixer.fix(task.as(WalkRoot)) }
  end

  # A reader when no *read* is given; else the replay of *read*.
  def initialize(@program : Program, @read = nil)
    @fixed = Set(Def).new.compare_by_identity
  end

  # A def or root is risky when one it calls is: its replay could not stop
  # where that one's real walk made what was read stale.
  private def self.spread_risk(read : Hash(Task, Read)) : Nil
    pending = [] of Def
    callers = Hash(Def, Array(Task)).new.compare_by_identity
    read.each do |task, entry|
      pending << task if entry.risky? && task.is_a?(Def)
      entry.events.each { |event| (callers[event] ||= [] of Task) << task if event.is_a?(Def) }
    end
    while target = pending.pop?
      callers[target]?.try &.each do |caller|
        entry = read[caller]
        next if entry.risky?
        entry.risky = true
        pending << caller if caller.is_a?(Def)
      end
    end
  end

  # --- reading, on a worker -------------------------------------------------

  def read(task : Task) : {Read, Array(Task)}
    @events = [] of Event
    @found = [] of Task
    @risky = false
    case task
    in WalkRoot then task.node.accept self
    in Def      then task.accept_children self
    end
    {Read.new(@events, @risky), @found}
  end

  private def reading? : Bool
    @read.nil?
  end

  # --- writing, in the walk's order ------------------------------------------

  def fix(task : WalkRoot) : Nil
    read = @read.not_nil![task]
    if @dirty || read.risky?
      task.node.accept self
    else
      replay(read.events)
    end
  end

  private def fix_def(target_def : Def) : Nil
    return unless @fixed.add?(target_def)
    write(target_def) { target_def.type = @program.no_return unless target_def.type? }
    read = @read.not_nil![target_def]?
    if @dirty || read.nil? || read.risky?
      target_def.accept_children self
    else
      replay(read.events)
    end
  end

  private def replay(events : Array(Event)) : Nil
    events.each do |event|
      case event
      when Def         then fix_def(event)
      when Block       then fix_block(event)
      when ProcLiteral then fix_proc_literal(event)
      when ProcPointer then fix_proc_pointer(event)
      end
    end
  end

  # Writes a type, noting when the write may have reached beyond *node*.
  private def write(node : ASTNode, & : ->) : Nil
    observed = node.iyi_observed?
    had = node.type?
    yield
    @dirty = true if observed && !node.type?.same?(had)
  end

  private def fix_block(block : Block) : Nil
    write(block) { block.type = @program.no_return unless block.type? }
  end

  private def fix_proc_literal(node : ProcLiteral) : Nil
    write(node.def) { node.def.type = @program.no_return unless node.def.type? }
  end

  private def fix_proc_pointer(node : ProcPointer) : Nil
    return unless !node.type? && node.call?
    observed = node.iyi_observed? || node.call.iyi_observed?
    arg_types = node.call.args.map &.type
    arg_types.push @program.no_return
    node.type = node.call.type = @program.proc_of(arg_types)
    @dirty = true if observed
  end

  # A write a worker met: whether it may reach beyond its node.
  private def may_write(event : Event, node : ASTNode) : Nil
    @events << event
    @risky = true if node.iyi_observed?
  end

  # --- the walk -------------------------------------------------------------

  def visit(node : Def)
    node.hook_expansions.try &.each &.accept self
    false
  end

  def visit(node : ClassDef)
    node.hook_expansions.try &.each &.accept self
    true
  end

  def visit(node : Include)
    node.hook_expansions.try &.each &.accept self
    false
  end

  def visit(node : Extend)
    node.hook_expansions.try &.each &.accept self
    false
  end

  def visit(node : Macro)
    false
  end

  def visit(node : ProcLiteral)
    node.def.body.accept self
    if reading?
      may_write(node, node.def) unless node.def.type?
    else
      fix_proc_literal(node)
    end
    false
  end

  def visit(node : ProcPointer)
    if expanded = node.expanded
      expanded.accept(self)
    else
      node.call?.try &.accept self
    end
    false
  end

  def end_visit(node : ProcPointer)
    if reading?
      if !node.type? && (call = node.call?)
        @events << node
        @risky = true if node.iyi_observed? || call.iyi_observed?
      end
    else
      fix_proc_pointer(node)
    end
  end

  def visit(node : ExpandableNode)
    node.expanded.try &.accept self
    false
  end

  def end_visit(node : Call)
    if expanded = node.expanded
      expanded.accept self
    end

    # If the block doesn't have a type, it's a no-return.
    block = node.block
    if block && !block.type?
      if reading?
        may_write(block, block)
      else
        fix_block(block)
      end
    end

    node.target_defs.try &.each do |target_def|
      if reading?
        @events << target_def
        @found << target_def
        @risky = true if !target_def.type? && target_def.iyi_observed?
      else
        fix_def(target_def)
      end
    end
  end

  def visit(node : ASTNode)
    true
  end
end
