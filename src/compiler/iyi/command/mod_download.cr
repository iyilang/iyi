require "../mod/installer"
require "../mod/zip"
require "json"

class Iyi::Command
  private def mod_download
    json = false
    args = [] of String
    options.each do |arg|
      case arg
      when "-json", "--json" then json = true
      when "-h", "--help"
        puts "Usage: #{Command.program_name} mod download [-json] path@vVERSION..."
        return
      else
        args << arg
      end
    end
    abort! "mod download needs at least one path@vVERSION", :USAGE_ERROR if args.empty?
    begin
      checks = Mod::Sum.checker(Dir.current)
      results = [] of NamedTuple(path: String, version: String, info: String, mod: String, zip: String, dir: String, sum: String, mod_sum: String)
      args.each do |arg|
        path, separator, spelled = arg.rpartition('@')
        raise Mod::ModError.new("expected path@vVERSION, got #{arg}") if separator.empty? || !spelled.starts_with?('v')
        manifest = Mod::ModFile.parse("module #{path}\nrequire #{path} #{spelled}\n", "argument")
        selected = manifest.requirements.first
        selection = Mod::Selection.new(path, selected.version)
        # The version as the archive's root and the report spell it, the
        # one every later extraction of this zip expects.
        version = "v#{selected.version}"
        text = Mod::Fetcher.manifest(path, selected.version) { |fetched| checks.manifest(selection, fetched) }
        dir = Mod::Installer.checkout(checks, selection)
        info = Mod::Fetcher.download_path(path, selected.version, "info")
        mod = Mod::Fetcher.download_path(path, selected.version, "mod")
        zip = Mod::Fetcher.download_path(path, selected.version, "zip")
        Mod::Fetcher.store_download(info, Mod::Fetcher.info(path, selected.version))
        Mod::Fetcher.store_download(mod, text)
        Dir.mkdir_p(File.dirname(zip))
        temp = File.tempfile("module-", ".zip", dir: File.dirname(zip))
        begin
          temp.close
          Mod::Zip.write(dir, path, version, temp.path)
          File.rename(temp.path, zip)
        ensure
          temp.close unless temp.closed?
          File.delete?(temp.path)
        end
        results << {path: path, version: version, info: info, mod: mod, zip: zip, dir: dir,
                    sum: Mod::Sum.tree_hash(dir), mod_sum: Mod::Sum.manifest_hash(text)}
      end
      # Outside a module there is no iyi.sum to write, as `go mod download`
      # writes no go.sum there; the hashes were still checked.
      checks.write if File.file?(File.join(Dir.current, "iyi.mod"))
      results.each do |result|
        if json
          puts JSON.build { |builder| builder.object { builder.field "Path", result[:path]; builder.field "Version", result[:version]; builder.field "Info", result[:info]; builder.field "Mod", result[:mod]; builder.field "Zip", result[:zip]; builder.field "Dir", result[:dir]; builder.field "Sum", result[:sum]; builder.field "ModSum", result[:mod_sum] } }
        else
          puts "#{result[:path]}@#{result[:version]}"
        end
      end
    rescue ex : Mod::ModError | ArgumentError
      abort! "mod download: #{ex.message}", :USAGE_ERROR
    end
  end

  private def mod_verify
    if options.any? { |arg| arg == "-h" || arg == "--help" }
      puts "Usage: #{Command.program_name} mod verify"
      return
    end
    unless options.empty?
      abort! "mod verify takes no arguments", :USAGE_ERROR
    end
    begin
      sum_path = File.join(Dir.current, "iyi.sum")
      raise Mod::ModError.new("no iyi.sum in this directory") unless File.file?(sum_path)
      Mod::Sum.checker(Dir.current)
      File.each_line(sum_path) do |line|
        fields = line.split
        next unless fields.size == 3
        path, spelled, expected = fields
        Mod::ModFile.parse("module #{path}\n", sum_path)
        manifest = spelled.ends_with?("/iyi.mod")
        spelled = spelled.rchop("/iyi.mod") if manifest
        next unless spelled.starts_with?('v') && expected.starts_with?("h2:")
        version = SemanticVersion.parse(spelled.lchop('v'))
        dir = Mod::Fetcher.cache_target(path, version)
        if File.file?(File.join(dir, "iyi.mod"))
          actual = manifest ? Mod::Sum.manifest_hash(File.read(File.join(dir, "iyi.mod"))) : Mod::Sum.tree_hash(dir)
          raise Mod::Sum.changed("#{path} #{fields[1]}", sum_path, expected, actual) unless actual == expected
        end
        cached = Mod::Fetcher.download_path(path, version, manifest ? "mod" : "zip")
        next unless File.file?(cached)
        if manifest
          actual = Mod::Sum.manifest_hash(File.read(cached))
          raise Mod::Sum.changed("#{path} #{fields[1]}", sum_path, expected, actual) unless actual == expected
        else
          scratch = File.tempname("iyi-verify")
          begin
            Mod::Zip.extract(cached, path, spelled, scratch)
            actual = Mod::Sum.tree_hash(scratch)
            raise Mod::Sum.changed("#{path} #{fields[1]}", sum_path, expected, actual) unless actual == expected
          ensure
            FileUtils.rm_rf(scratch)
          end
        end
      end
      puts "all cached modules verified"
    rescue ex : Mod::ModError | ArgumentError
      abort! "mod verify: #{ex.message}", :USAGE_ERROR
    end
  end
end
