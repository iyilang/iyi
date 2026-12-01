# Implementation of the `crystal env` command

class Iyi::Command
  private def env
    var_names = [] of String

    OptionParser.parse(@options) do |opts|
      opts.banner = env_usage

      opts.on("-h", "--help", "Show this message") do
        puts opts
        exit
      end

      # iyi: and the names after `--` too, which `iyi env -- IYI_PATH` puts
      # there: only `before` was read, so it printed every variable as a
      # shell script, exit 0, for a caller who had asked for one value.
      opts.unknown_args do |before, after|
        var_names = before + after
      end
    end

    # iyi: the same compiler ships under two names. `iyi env` prints `IYI_*`;
    # `crystal env` prints `CRYSTAL_*`, because Crystal's own specs and anyone
    # invoking the compatibility binary ask for Crystal's names. `CRYSTAL_VERSION`
    # is Crystal's version under both, which is what `--version` reports as the
    # upstream number.
    prefix = Command.program_name.upcase
    vars = {
      "#{prefix}_CACHE_DIR"    => CacheDir.instance.dir,
      "#{prefix}_EXEC_PATH"    => Iyi::Config.exec_path || "",
      "#{prefix}_PATH"         => IyiPath.default_path,
      "CRYSTAL_VERSION"        => Config.version || "",
      "#{prefix}_LIBRARY_PATH" => IyiLibraryPath.default_path,
      "#{prefix}_OPTS"         => Config.env("OPTS") || "",
    }
    if prefix == "IYI"
      vars["IYI_PROXY"] = ENV["IYI_PROXY"]? || "direct"
      vars["IYI_SUMDB"] = ENV["IYI_SUMDB"]? || "off"
      vars["IYI_PRIVATE"] = ENV["IYI_PRIVATE"]? || ""
      vars["IYI_NOPROXY"] = ENV["IYI_NOPROXY"]?.presence || vars["IYI_PRIVATE"]
      vars["IYI_NOSUMDB"] = ENV["IYI_NOSUMDB"]?.presence || vars["IYI_PRIVATE"]
    end

    if var_names.empty?
      vars.each do |key, value|
        puts "#{key}=#{Process.quote(value)}"
      end
    else
      # iyi: `puts vars[key]?` printed an empty line for a name the table
      # does not have — indistinguishable from a variable that is set and
      # empty — and exit 0 told the caller it had been handed a value. The
      # list of what there is comes off the table itself, so the two cannot
      # drift apart.
      if unknown = var_names.find { |name| !vars.has_key?(name) }
        abort! "env: no such variable: #{unknown}. It prints #{vars.keys.join(", ")}", :USAGE_ERROR
      end
      var_names.each do |key|
        puts vars[key]
      end
    end
  end

  private def env_usage
    <<-USAGE
    Usage: #{Command.program_name} env [var ...]

    Prints #{Command.program_name} environment information.

    By default it prints information as a shell script.
    If one or more variable names is given as arguments,
    it prints the value of each named variable on its own line.

    Options:
    USAGE
  end
end
