# iyi: `iyi mod graph` and `iyi mod why MODULE` - the selected module graph
# as the resolver reads it (SPEC.md III.7).
#
# `graph` prints every requirement edge: the root module names each
# requirement without a version of its own, and a dependency names the exact
# version whose manifest wrote each line. `why` answers the question a
# transitive requirement raises - who asked for this, and what did MVS pick -
# with every requirement that asks for the module, each with a path from the
# root. A path through a version that lost the highest-minimum choice still
# counts, because its manifest's requirements were read too.
require "../mod/installer"

class Iyi::Command
  private def mod_graph
    while option = options.shift?
      case option
      when "--help", "-h"
        puts mod_graph_usage
        exit
      else
        abort! "mod graph: unexpected '#{option}'; it reads the iyi.mod in this directory", :USAGE_ERROR
      end
    end

    root, resolution = mod_resolution("mod graph")
    if resolution.edges.empty?
      puts "#{root.path} requires nothing"
      return
    end
    resolution.edges.each { |edge| puts edge }
  end

  private def mod_why
    target = nil
    while option = options.shift?
      case option
      when "--help", "-h"
        puts mod_why_usage
        exit
      when .starts_with?('-')
        abort! "mod why: unknown flag #{option}", :USAGE_ERROR
      else
        abort! "mod why: one module path, and '#{option}' is a second", :USAGE_ERROR if target
        target = option
      end
    end

    unless target
      abort! "expected a module path (`#{Command.program_name} mod why example.com/user/lib`)", :USAGE_ERROR
    end
    abort! "mod why: the module path cannot be empty", :USAGE_ERROR if target.empty?
    begin
      Mod::ModFile.check_module_path(target)
    rescue ex : Mod::ModError
      abort! "mod why: #{ex.message}", :USAGE_ERROR
    end

    root, resolution = mod_resolution("mod why")
    if target == root.path
      puts "#{target} is this module's own path"
      return
    end

    incoming = resolution.edges.select { |edge| edge.requirement.path == target }
    if incoming.empty?
      puts "#{target} is not required by #{root.path}"
      return
    end

    if selection = resolution.selections.find { |candidate| candidate.path == target }
      versions = incoming.map { |edge| edge.requirement.version }.uniq.sort
      asked = versions.map { |version| "v#{version}" }.join(", ")
      puts "#{target} v#{selection.version} is selected: the highest minimum (#{asked})"
    end
    puts
    puts "required through:"
    parents = mod_why_parents(root, resolution.edges)
    incoming.sort_by! do |edge|
      {edge.from_version.nil? ? 0 : 1, edge.from_path, edge.from_version.try(&.to_s) || "",
       edge.requirement.version.to_s}
    end
    incoming.each do |edge|
      chain = mod_why_chain(parents, {edge.from_path, edge.from_version})
      chain << "#{edge.requirement.path} v#{edge.requirement.version}"
      puts "  #{chain.join(" -> ")}"
    end
  end

  # The root manifest, parsed, and the resolution `mod graph` and `mod why`
  # read. Nothing is written: the graph is the exploratory walk, with manifest
  # hashes checked against iyi.sum as every other verb checks them.
  private def mod_resolution(command : String) : {Mod::ModFile, Mod::Resolution}
    dir = Dir.current
    manifest_path = File.join(dir, Mod::Installer::MANIFEST)
    unless File.file?(manifest_path)
      abort! "#{command}: there is no iyi.mod in #{Iyi.relative_filename(dir)}; " \
             "`#{Command.program_name} init MODULE` writes one", :USAGE_ERROR
    end
    begin
      root = Mod::ModFile.parse(File.read(manifest_path), manifest_path)
      resolution = Mod::Installer.resolution(dir, root)
    rescue ex : Mod::ModError
      abort! "#{command}: #{ex.message}", :USAGE_ERROR
    end
    {root, resolution}
  end

  # For every manifest the graph reached, the manifest that first required it
  # on a shortest path from the root. Keys and values are
  # `{module path, version}`, with the root's version nil.
  private def mod_why_parents(root : Mod::ModFile, edges : Array(Mod::Edge)) : Hash({String, SemanticVersion?}, {String, SemanticVersion?})
    start = {root.path, nil.as(SemanticVersion?)}
    children = Hash({String, SemanticVersion?}, Array({String, SemanticVersion?})).new do |hash, key|
      hash[key] = [] of {String, SemanticVersion?}
    end
    edges.each do |edge|
      from = {edge.from_path, edge.from_version}
      to = {edge.requirement.path, edge.requirement.version}
      children[from] << to
    end

    parents = {} of {String, SemanticVersion?} => {String, SemanticVersion?}
    seen = Set({String, SemanticVersion?}).new
    queue = [start]
    seen.add(start)
    while node = queue.shift?
      children[node].each do |child|
        next unless seen.add?(child)
        parents[child] = node
        queue << child
      end
    end
    parents
  end

  # The labels on a shortest path the breadth-first walk found, root first.
  private def mod_why_chain(parents : Hash({String, SemanticVersion?}, {String, SemanticVersion?}), finish : {String, SemanticVersion?}) : Array(String)
    chain = [] of String
    node = finish
    while parent = parents[node]?
      chain << mod_why_node(node)
      node = parent
    end
    chain << mod_why_node(node)
    chain.reverse!
  end

  private def mod_why_node(node : {String, SemanticVersion?}) : String
    if version = node[1]
      "#{node[0]} v#{version}"
    else
      node[0]
    end
  end

  private def mod_graph_usage
    <<-USAGE
    Usage: #{Command.program_name} mod graph

    List every requirement edge the resolver reads for the iyi.mod in this
    directory: the root module requires each dependency at the version its
    line names, and a dependency names the minimum its own manifest states,
    at the exact version whose manifest was read - including a version MVS
    outbids, whose requirements still count.
    USAGE
  end

  private def mod_why_usage
    <<-USAGE
    Usage: #{Command.program_name} mod why MODULE

    Say why MODULE is in this project's build: the highest minimum MVS
    selects and every requirement that asks for it, each with a path from
    the root manifest. A requirement read from a version that lost the
    selection is included, because its minimum can raise another module. A
    module nothing requires is named as such.
    USAGE
  end
end
