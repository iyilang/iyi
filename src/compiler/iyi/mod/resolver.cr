# iyi: minimal version selection — SPEC.md III.7's whole algorithm, quoted:
# "for each module in the graph, take the highest of the minimum versions
# anything asked for." No solver, no lockfile to fight over in a merge, and
# adding a dependency cannot silently upgrade an unrelated one.
#
# The resolver walks a worklist: the root manifest's requirements seed it,
# every visited module's own manifest feeds it, and a path's answer only
# ever goes up. Termination is the usual MVS argument — versions per path
# form a finite set the walk only climbs.
#
# Fetching is a seam (`&fetch`), so the algorithm is a pure function the
# specs can drive with a table and the build drives with git.
require "./modfile"

module Iyi::Mod
  record Selection, path : String, version : SemanticVersion do
    def to_s(io : IO) : Nil
      io << path << " v" << version
    end
  end

  # One requirement read from a manifest in the resolved graph. The root has
  # no version of its own; a dependency's edge names the exact version whose
  # manifest wrote it, which can be a version MVS outbids.
  record Edge, from_path : String, from_version : SemanticVersion?, requirement : Requirement do
    def to_s(io : IO) : Nil
      io << from_path
      if version = from_version
        io << " v" << version
      end
      io << " -> " << requirement.path << " v" << requirement.version
    end
  end

  record Resolution, selections : Array(Selection), edges : Array(Edge)

  module Resolver
    # *root* is the program's own manifest. *fetch* answers a module's
    # manifest at an exact version — from a checkout, a fixture, or a test
    # table — and its cost is why visited pairs are asked exactly once.
    def self.resolve(root : ModFile, &fetch : String, SemanticVersion -> ModFile) : Array(Selection)
      resolve_with_edges(root) { |path, version| fetch.call(path, version) }.selections
    end

    # The same walk, keeping every requirement edge it read. `edges` is
    # ordered with the root's first, then by the manifest that wrote each,
    # so the graph says the same thing on every run.
    def self.resolve_with_edges(root : ModFile, &fetch : String, SemanticVersion -> ModFile) : Resolution
      chosen = {} of String => SemanticVersion
      queue = [] of {String, SemanticVersion?, Requirement}
      root.requirements.each { |requirement| queue << {root.path, nil, requirement} }
      visited = Set({String, SemanticVersion}).new
      edges = [] of Edge

      while entry = queue.shift?
        from_path, from_version, requirement = entry
        edges << Edge.new(from_path, from_version, requirement)
        if requirement.path == root.path
          raise ModError.new("#{root.path} requires itself; a module's own version is whatever is checked out")
        end

        current = chosen[requirement.path]?
        chosen[requirement.path] = requirement.version if current.nil? || requirement.version > current

        # The manifest of the exact version asked for, even when a higher
        # one is already chosen: its requirements are still minimums the
        # graph stated, and MVS honours every stated minimum.
        next unless visited.add?({requirement.path, requirement.version})
        manifest = fetch.call(requirement.path, requirement.version)
        unless manifest.path == requirement.path
          raise ModError.new(
            "#{requirement.path} v#{requirement.version} says it is '#{manifest.path}'; " \
            "identity is the path, and these disagree")
        end
        manifest.requirements.each do |child|
          queue << {manifest.path, requirement.version, child}
        end
      end

      selections = chosen.map { |path, version| Selection.new(path, version) }.sort_by!(&.path)
      edges.sort_by! do |edge|
        {edge.from_version.nil? ? 0 : 1, edge.from_path, edge.from_version.try(&.to_s) || "",
         edge.requirement.path, edge.requirement.version.to_s}
      end
      Resolution.new(selections, edges)
    end
  end
end
