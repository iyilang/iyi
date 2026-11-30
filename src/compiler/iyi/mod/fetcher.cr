# iyi: the fetcher — a module path at an exact version becomes a checkout
# in the cache, once. Source only (III.7 first version, step 1); the
# artifact half of the registry design waits for its signature story.
#
# A path fetches from `https://<path>.git` at tag `v<version>`, shallow.
# `IYI_MOD_MIRROR=<dir>` redirects every fetch to `<dir>/<path>` instead —
# the offline hook the gates run on, and the reason nothing here needs a
# network to be tested. The checkout lands in
# `<cache>/mod/<path>@v<version>/` and is treated as immutable once its
# manifest is readable: a second build reads, never refetches.
#
# A commit no tag names has a pseudo-version, Go's spelling:
# `v0.0.0-20260801120000-abcdef123456` when no version tag is behind it,
# `v1.2.4-0.20260801120000-abcdef123456` after v1.2.3, and
# `v1.3.0-rc.1.0.20260801120000-abcdef123456` after a pre-release. The
# time is the commit's, in UTC, and the hash its first twelve hex digits.
# It sorts above the tag it follows and below the next release, so minimal
# version selection orders it among the tags without knowing it is not
# one. A pseudo-version is fetched by its commit from a whole clone, and is
# refused unless the commit's own time and tags spell exactly it.
require "file_utils"
require "./modfile"
require "../codegen/cache_dir"
require "json"
require "./proxy"
require "./zip"

module Iyi::Mod
  module Fetcher
    # The checkout directory for *path* at *version*. A cached checkout is
    # handed to *check* as it is. A missing one is fetched into a staging
    # directory and handed to *check* there - the caller's iyi.sum and
    # checksum-database verification - and only a tree *check* returns from
    # is renamed into the cache, and only then is a proxy's zip kept. A tree
    # that failed verification is never where a later build reads, so a
    # project with no iyi.sum line cannot inherit what another refused.
    def self.checkout(path : String, version : SemanticVersion, & : String ->) : String
      target = cache_target(path, version)
      if File.exists?(File.join(target, "iyi.mod"))
        yield target
        return target
      end
      ModFile.check_major(path, version)
      parent = File.dirname(target)
      Dir.mkdir_p(parent)
      staging, archive = stage(path, version, parent)
      begin
        yield staging
        settle(staging, target)
        store_download(download_path(path, version, "zip"), archive) if archive
      ensure
        FileUtils.rm_rf(staging)
      end
      target
    end

    # A staging directory holding *path* at *version*, and the proxy's zip
    # when that is where it came from and it is not stored yet.
    private def self.stage(path : String, version : SemanticVersion, parent : String) : {String, Bytes?}
      archive_path = download_path(path, version, "zip")
      if File.file?(archive_path)
        return {extract_proxy(path, version, parent, File.read(archive_path).to_slice), nil}
      end
      if bytes = Proxy.get(path, "@v/#{Proxy.escape("v#{version}")}.zip")
        return {extract_proxy(path, version, parent, bytes), bytes}
      end
      held = held_path(path, version)
      if File.file?(File.join(held, "iyi.mod"))
        staging = File.tempname("fetch", nil, dir: parent)
        File.rename(held, staging)
        return {staging, nil}
      end
      {clone(path, version, parent), nil}
    end

    # Where a clone made only to read its manifest waits, outside every
    # checkout path, until a checkout verifies it: `@v` is no module path's
    # segment, so no module's checkout can land here.
    private def self.held_path(path : String, version : SemanticVersion) : String
      Iyi::CacheDir.instance.join("mod/cache/vcs/#{Proxy.escape(path)}/@v/#{Proxy.escape("v#{version}")}")
    end

    # The repository's tree at *version*, without .git, in a new directory
    # under *parent*.
    private def self.clone(path : String, version : SemanticVersion, parent : String) : String
      remote = remote_for(path)
      tag = "v#{version}"

      # Into a temp name, renamed on success, so a killed fetch cannot
      # leave a directory that looks fetched.
      staging = File.tempname("fetch", nil, dir: parent)
      if prefix = pseudo_commit(version)
        begin
          clone_history(path, staging)
          sha = commit(staging, prefix)
          unless sha
            raise ModError.new("cannot fetch #{path} v#{version}: #{remote} has no commit #{prefix}")
          end
          spelled = version_of(staging, path, sha)
          unless spelled == version
            raise ModError.new(
              "#{path} v#{version} is not that commit's version: #{prefix} is v#{spelled}. " \
              "A pseudo-version is the commit's own time and hash after the version tag behind it; " \
              "`iyi get #{path}@#{prefix}` writes it")
          end
          git(staging, "checkout", "--quiet", "--detach", sha) ||
            raise ModError.new("cannot check out #{prefix} of #{path}")
        rescue ex : ModError
          FileUtils.rm_rf(staging)
          raise ex
        end
      else
        args = ["clone", "--quiet"] + KEEP_BYTES + ["--depth", "1", "--branch", tag, "--", remote, staging]
        output = IO::Memory.new
        status = Process.run("git", args, output: output, error: output, env: {"GIT_TERMINAL_PROMPT" => "0"})
        unless status.success?
          FileUtils.rm_rf(staging)
          raise ModError.new(
            "cannot fetch #{path} v#{version} from #{remote}:\n#{output.to_s.strip}\n" \
            "A version is a git tag, `#{tag}`, on the repository the path names.")
        end
      end

      unless File.exists?(File.join(staging, "iyi.mod"))
        FileUtils.rm_rf(staging)
        raise ModError.new(
          "#{path} v#{version} has no iyi.mod at its root; " \
          "a module says whose it is before anything can require it")
      end

      FileUtils.rm_rf(File.join(staging, ".git"))
      staging
    end

    private def self.settle(staging : String, target : String) : Nil
      File.rename(staging, target)
    rescue ex : File::Error
      # Two builds raced, and the other renamed its checkout to *target*
      # first. rename(2) of a directory onto a non-empty one fails with
      # ENOTEMPTY (EEXIST on some systems, access denied on Windows), so
      # every refusal is asked the same question: is there a whole
      # checkout at *target* now? Then it is as good as ours, and ours
      # goes. Anything else is this build's to report.
      raise ex unless File.exists?(File.join(target, "iyi.mod"))
    end

    # MVS needs the manifest, not the whole source tree. *check* sees the
    # text before it is stored or returned: a proxy's `.mod` is kept only
    # once it passes, and a clone made to read it waits outside the cache
    # until a checkout verifies the whole tree.
    def self.manifest(path : String, version : SemanticVersion, & : String ->) : String
      checkout_manifest = File.join(cache_target(path, version), "iyi.mod")
      cached = download_path(path, version, "mod")
      text =
        if File.file?(checkout_manifest)
          File.read(checkout_manifest)
        elsif File.file?(cached)
          File.read(cached)
        end
      if text
        yield text
        return text
      end
      if bytes = Proxy.get(path, "@v/#{Proxy.escape("v#{version}")}.mod")
        raise ModError.new("#{path} v#{version}: iyi.mod exceeds 16 MiB") if bytes.size > 16 * 1024 * 1024
        text = String.new(bytes)
        yield text
        store_download(cached, bytes)
        return text
      end
      ModFile.check_major(path, version)
      held = held_path(path, version)
      unless File.file?(File.join(held, "iyi.mod"))
        Dir.mkdir_p(File.dirname(held))
        staging = clone(path, version, File.dirname(held))
        begin
          settle(staging, held)
        ensure
          FileUtils.rm_rf(staging)
        end
      end
      text = File.read(File.join(held, "iyi.mod"))
      yield text
      store_download(cached, text)
      text
    end

    # The zip's tree in a new staging directory under *parent*.
    private def self.extract_proxy(path : String, version : SemanticVersion, parent : String, bytes : Bytes) : String
      archive = File.tempfile("module-", ".zip", dir: parent)
      staging = File.tempname("fetch", nil, dir: parent)
      begin
        archive.write(bytes)
        archive.close
        Zip.extract(archive.path, path, "v#{version}", staging)
        unless File.file?(File.join(staging, "iyi.mod"))
          raise ModError.new("#{path} v#{version} has no iyi.mod")
        end
        staging
      rescue ex
        FileUtils.rm_rf(staging)
        raise ex
      ensure
        archive.close unless archive.closed?
        File.delete?(archive.path)
      end
    end

    # Exact proxy requests are not constrained by the cached version list:
    # a newly published tag may be available before that list refreshes.
    def self.has_version?(path : String, version : SemanticVersion) : Bool
      if bytes = Proxy.get(path, "@v/#{Proxy.escape("v#{version}")}.info")
        return proxy_version(path, bytes) == version
      end
      versions(path).includes?(version)
    end

    # The versions *path* has, from its repository's tags: every `vX.Y.Z`
    # (with or without a pre-release), highest last. A tag that is not a
    # version is some other tag, and is not one to choose.
    def self.versions(path : String) : Array(SemanticVersion)
      if bytes = Proxy.get(path, "@v/list")
        found = [] of SemanticVersion
        String.new(bytes).each_line do |line|
          value = line.strip
          next unless value.starts_with?('v')
          if version = SemanticVersion.parse?(value.lchop('v'))
            found << version
          end
        end
        _, major = ModFile.split_major(path)
        return found.select { |version| major ? version.major == major : version.major <= 1 }.sort!
      end
      remote = remote_for(path)
      output = IO::Memory.new
      errors = IO::Memory.new
      status = Process.run("git", ["ls-remote", "--tags", "--refs", "--", remote], output: output, error: errors, env: {"GIT_TERMINAL_PROMPT" => "0"})
      unless status.success?
        raise ModError.new(
          "cannot list the versions of #{path} at #{remote}:\n#{errors.to_s.strip}\n" \
          "A module's path names its repository, and its versions are that repository's `v1.2.3` tags.")
      end
      found = [] of SemanticVersion
      output.to_s.each_line do |line|
        ref = line.split('\t')[1]?
        next unless ref && ref.starts_with?("refs/tags/v")
        begin
          found << SemanticVersion.parse(ref.lchop("refs/tags/v"))
        rescue ArgumentError
        end
      end
      # Only the versions this path can have: its suffix's major, or v0 and
      # v1 for a path without one. The repository's v2 tags are
      # `<path>/v2`'s, and a `get` of the plain path must not cross into them.
      _, major = ModFile.split_major(path)
      found.select! { |version| major ? version.major == major : version.major <= 1 }
      found.sort!
    end

    # The version `iyi get` means by "latest": the highest release, or the
    # highest pre-release when there is no release at all. A pre-release is
    # something its author has not called done, and nobody asked for one by
    # asking for the latest. A repository with no version tag at all has
    # its default branch, as a pseudo-version.
    def self.latest(path : String) : SemanticVersion
      if bytes = Proxy.get(path, "@latest")
        return proxy_version(path, bytes)
      end
      versions = self.versions(path)
      return version_at(path, "HEAD") if versions.empty?
      versions.reverse.find { |version| version.prerelease.identifiers.empty? } || versions.last
    end

    # The version *ref* - a branch, a tag, or a commit - names in *path*'s
    # repository: the commit's own version tag when it has one, else its
    # pseudo-version. What `iyi get PATH@main` writes.
    def self.version_at(path : String, ref : String) : SemanticVersion
      if ref.starts_with?('-')
        raise ModError.new("'#{ref}' is not a branch, a tag or a commit")
      end
      unless ref.each_char.all? { |c| c.ascii_letter? || c.ascii_number? || c.in?('.', '-', '_', '/') } &&
             ref.split('/').none? { |segment| segment.empty? || segment == "." || segment == ".." }
        raise ModError.new("'#{ref}' is not a safe branch, tag or commit")
      end
      if bytes = Proxy.get(path, "@v/#{Proxy.escape(ref)}.info")
        return proxy_version(path, bytes)
      end
      parent = Iyi::CacheDir.instance.join("mod")
      Dir.mkdir_p(parent)
      scratch = File.tempname("ref", nil, dir: parent)
      begin
        clone_history(path, scratch)
        sha = commit(scratch, ref) || commit(scratch, "origin/#{ref}")
        unless sha
          raise ModError.new("#{path} has no `#{ref}` at #{remote_for(path)}; `@` names a version, a branch, a tag or a commit")
        end
        version_of(scratch, path, sha)
      ensure
        FileUtils.rm_rf(scratch)
      end
    end

    private def self.proxy_version(path : String, bytes : Bytes) : SemanticVersion
      version = JSON.parse(String.new(bytes))["Version"].as_s
      raise ModError.new("proxy returned an invalid version for #{path}") unless version.starts_with?('v')
      parsed = SemanticVersion.parse(version.lchop('v'))
      ModFile.check_major(path, parsed)
      parsed
    rescue ex : JSON::ParseException | ArgumentError | KeyError | TypeCastError
      raise ModError.new("proxy returned invalid version information for #{path}: #{ex.message}")
    end

    # The commit a pseudo-version names - its hash prefix - or nil for a
    # tag's version.
    def self.pseudo_commit(version : SemanticVersion) : String?
      last = version.prerelease.identifiers.last?
      return unless last.is_a?(String)
      stamp, dash, hash = last.partition('-')
      return unless dash == "-" && stamp.size == 14 && stamp.each_char.all?(&.ascii_number?)
      return unless hash.size == 12 && hash.each_char.all? { |c| c.ascii_number? || c.in?('a'..'f') }
      hash
    end

    # *sha*'s version in the clone at *dir*, for *path*: the highest version
    # tag on the commit itself, else the pseudo-version after the highest
    # version tag behind it. Only tags the path can have count, as in
    # `versions`: a v2 tag is `<path>/v2`'s.
    private def self.version_of(dir : String, path : String, sha : String) : SemanticVersion
      _, major = ModFile.split_major(path)
      tags = ->(filter : String) do
        found = [] of SemanticVersion
        (git(dir, "tag", "--list", "v*", filter, sha) || "").each_line do |line|
          next unless version = SemanticVersion.parse?(line.strip.lchop('v'))
          found << version if major ? version.major == major : version.major <= 1
        end
        found.max?
      end
      if own = tags.call("--points-at")
        return own
      end
      seconds = (git(dir, "show", "-s", "--format=%ct", sha) || "").strip.to_i64? ||
                raise ModError.new("cannot read the time of #{sha[0, 12]} in #{path}")
      stamp = "#{Time.unix(seconds).to_s("%Y%m%d%H%M%S")}-#{sha[0, 12]}"
      spelled =
        if base = tags.call("--merged")
          if base.prerelease.identifiers.empty?
            "#{base.major}.#{base.minor}.#{base.patch + 1}-0.#{stamp}"
          else
            "#{base.major}.#{base.minor}.#{base.patch}-#{base.prerelease}.0.#{stamp}"
          end
        else
          "#{major || 0}.0.0-#{stamp}"
        end
      SemanticVersion.parse(spelled)
    end

    # The bytes a checkout writes are the bytes the tag holds, which is
    # what `iyi.sum` hashes: Git for Windows' own default,
    # `core.autocrlf=true`, wrote every text file with CRLF, and a package's
    # sum on Windows was not its sum anywhere else - an `iyi.sum` made on
    # Linux was refused as tampering. `core.eol` too: a package whose
    # `.gitattributes` says `* text=auto` has its text files written with
    # `core.eol`, whose default is the platform's, whatever autocrlf says -
    # CRLF on Windows, so that sum differed (`s1:6072c5fc...` against the
    # tag's `s1:51c6f1a1...`) until this was set. Written into the clone's
    # own config, so the checkout a whole clone makes later keeps it too.
    #
    # And `core.symlinks=false`, for the entry that is not a file. What a
    # repository stores for a symbolic link is its target text, and what a
    # checkout made of it was the machine's choice: a link where the file
    # system and the account allow one, a plain file holding the text
    # where they do not - which is Git for Windows as installed. `h2:`
    # hashes the kind of each entry, so one tag was two hashes. With this
    # a link is checked out as that plain file everywhere; a fetched tree
    # holds no link at all, and a package that reached a file of its own
    # through one has to hold the file.
    KEEP_BYTES = ["--config", "core.autocrlf=false", "--config", "core.eol=lf", "--config", "core.symlinks=false"]

    # A whole clone of *path*'s repository at *into*: a pseudo-version's
    # commit is on no tag a shallow clone could ask for, and its version
    # needs the tags behind it.
    private def self.clone_history(path : String, into : String) : Nil
      remote = remote_for(path)
      output = IO::Memory.new
      status = Process.run("git", ["clone", "--quiet"] + KEEP_BYTES + ["--no-checkout", "--", remote, into], output: output, error: output, env: {"GIT_TERMINAL_PROMPT" => "0"})
      unless status.success?
        raise ModError.new("cannot fetch #{path} from #{remote}:\n#{output.to_s.strip}")
      end
    end

    # The full hash of the commit *ref* names in the clone at *dir*.
    private def self.commit(dir : String, ref : String) : String?
      git(dir, "rev-parse", "--verify", "--quiet", "#{ref}^{commit}").try(&.strip.presence)
    end

    # git's output in *dir*, or nil when it fails.
    private def self.git(dir : String, *args : String) : String?
      output = IO::Memory.new
      status = Process.run("git", ["-C", dir] + args.to_a, output: output, error: IO::Memory.new, env: {"GIT_TERMINAL_PROMPT" => "0"})
      status.success? ? output.to_s : nil
    end

    # The repository *path* is fetched from: a `/vN` suffix is a major
    # version of the repository without it, not a repository of its own.
    # A relative mirror is the working directory's, as every other path
    # given to a verb is: handed to git as written, it was read from the
    # top of whatever repository the project sat in, and `IYI_MOD_MIRROR=
    # ../mirror` in a project inside one was "not a git repository".
    def self.remote_for(path : String) : String
      repository, _ = ModFile.split_major(path)
      if mirror = ENV["IYI_MOD_MIRROR"]?
        File.join(File.expand_path(mirror), repository)
      else
        "https://#{repository}.git"
      end
    end

    def self.info(path : String, version : SemanticVersion) : String
      spelling = "v#{version}"
      cached = download_path(path, version, "info")
      return File.read(cached) if File.file?(cached)
      if bytes = Proxy.get(path, "@v/#{Proxy.escape(spelling)}.info")
        text = String.new(bytes)
        unless proxy_version(path, bytes) == version
          raise ModError.new("proxy returned a different version for #{path}@#{spelling}")
        end
        store_download(cached, bytes)
        return text
      end
      parent = Iyi::CacheDir.instance.join("mod")
      Dir.mkdir_p(parent)
      scratch = File.tempname("info", nil, dir: parent)
      begin
        clone_history(path, scratch)
        ref = pseudo_commit(version) || spelling
        sha = commit(scratch, ref) || raise ModError.new("#{path} has no commit for #{spelling}")
        if pseudo_commit(version) && version_of(scratch, path, sha) != version
          raise ModError.new("#{path}@#{spelling} does not name the requested version")
        end
        time = git(scratch, "show", "-s", "--format=%cI", sha).try(&.strip) ||
               raise ModError.new("cannot read commit time for #{path}@#{spelling}")
        JSON.build do |json|
          json.object do
            json.field "Version", spelling
            json.field "Time", time
            json.field "Origin" do
              json.object do
                json.field "VCS", "git"
                json.field "URL", remote_for(path)
                json.field "Ref", "refs/tags/#{spelling}" unless pseudo_commit(version)
                json.field "Hash", sha
              end
            end
          end
        end
      ensure
        FileUtils.rm_rf(scratch)
      end
    end

    def self.download_path(path : String, version : SemanticVersion, extension : String) : String
      Iyi::CacheDir.instance.join("mod/cache/download/#{Proxy.escape(path)}/@v/#{Proxy.escape("v#{version}")}.#{extension}")
    end

    def self.store_download(path : String, data : String | Bytes) : Nil
      Dir.mkdir_p(File.dirname(path))
      temp = File.tempfile("download-", ".tmp", dir: File.dirname(path))
      begin
        data.is_a?(String) ? temp.print(data) : temp.write(data)
        temp.close
        File.rename(temp.path, path)
      ensure
        temp.close unless temp.closed?
        File.delete?(temp.path)
      end
    end

    def self.cache_target(path : String, version : SemanticVersion) : String
      # One entry under the compiler's cache root. The build rotation, which
      # keeps the ten most recent build directories, leaves `mod` alone
      # (`CacheDir::NOT_BUILDS`): a checkout iyi.sum pins is what a build
      # with no network reads, and `clear_cache` is what removes it.
      # The path is escaped as the download cache's is, so two paths that
      # differ only in case never share a checkout on a case-folding disk.
      Iyi::CacheDir.instance.join(File.join("mod", "#{Proxy.escape(path)}@v#{version}"))
    end
  end
end
