require "file/tempfile"
require "uri"
require "./modfile"
require "../codegen/cache_dir"

module Iyi::Mod
  # Transport shared by module proxies and the checksum database.
  module Proxy
    DEFAULT_LIMIT   =  1_048_576_i64
    ZIP_LIMIT       = 31_457_280_i64
    MOD_LIMIT       = 16_777_216_i64
    IDLE_TIMEOUT_MS =         30_000
    DEADLINE_MS     =        600_000

    class_property helper_path : String?

    class Failure < Exception
      getter status : Int32

      def initialize(message : String, @status : Int32 = 0)
        super(message)
      end

      def missing? : Bool
        @status == 404 || @status == 410
      end
    end

    record Source, location : String, fallback_any : Bool

    def self.sources : Array(Source)
      text = ENV["IYI_PROXY"]? || "direct"
      raise ModError.new("IYI_PROXY cannot be empty; use direct or off") if text.empty?
      entries = [] of Source
      start = 0
      text.each_char_with_index do |c, i|
        next unless c == ',' || c == '|'
        location = text[start...i]
        raise ModError.new("IYI_PROXY has an empty entry") if location.empty?
        entries << Source.new(location, c == '|')
        start = i + 1
      end
      location = text[start..]
      raise ModError.new("IYI_PROXY has an empty entry") if location.empty?
      entries << Source.new(location, false)
      entries
    end

    # Go's module escape is byte preserving except for ASCII uppercase.
    def self.escape(value : String) : String
      String.build do |io|
        value.each_char do |char|
          if char.ascii_uppercase?
            io << '!' << char.downcase
          else
            io << char
          end
        end
      end
    end

    # Match Go's path globs against a whole path prefix.
    def self.matches?(path : String, patterns : String) : Bool
      parts = path.split('/')
      patterns.split(',').any? do |pattern|
        next false if pattern.empty?
        if pattern.includes?('{') || pattern.includes?('}')
          raise ModError.new("invalid private module pattern: #{pattern}")
        end
        segments = pattern.split('/')
        next false if segments.size > parts.size
        segments.each_with_index.all? { |segment, i| File.match?(segment, parts[i]) }
      end
    rescue ex : File::BadPatternError
      raise ModError.new("invalid private module pattern: #{ex.message}")
    end

    def self.private?(path : String, variable : String) : Bool
      patterns = ENV[variable]? || ENV["IYI_PRIVATE"]? || ""
      matches?(path, patterns)
    end

    # Return nil to use git; an off source is never allowed to fall through.
    def self.get(path : String, suffix : String) : Bytes?
      return nil if private?(path, "IYI_NOPROXY")
      entries = sources
      entries.each_with_index do |source, index|
        case source.location
        when "direct"
          return nil
        when "off"
          raise ModError.new("IYI_PROXY=off: #{path} is not in the module cache")
        else
          begin
            limit = suffix.ends_with?(".zip") ? ZIP_LIMIT : (suffix.ends_with?(".mod") ? MOD_LIMIT : DEFAULT_LIMIT)
            return fetch("#{source.location.rstrip('/')}/#{escape(path)}/#{suffix}", limit)
          rescue ex : Failure
            if index + 1 < entries.size && (source.fallback_any || ex.missing?)
              next
            end
            raise ModError.new("IYI_PROXY: #{ex.message}")
          end
        end
      end
      raise ModError.new("IYI_PROXY has no usable source for #{path}")
    end

    def self.fetch(url : String, limit : Int64) : Bytes
      uri = URI.parse(url)
      unless {"https", "file"}.includes?(uri.scheme) && !uri.user && !uri.password && !uri.fragment && !uri.query
        raise Failure.new("unsupported URL #{url.inspect}; use https or file")
      end
      if uri.scheme == "file"
        unless uri.host.nil? || uri.host == "" || uri.host == "localhost"
          raise Failure.new("unsupported file host #{uri.host}")
        end
        path = URI.decode(uri.path)
        {% if flag?(:win32) %}
          path = path[1..] if path.size >= 3 && path[0] == '/' && path[1].ascii_letter? && path[2] == ':'
        {% end %}
        raise Failure.new("#{url}: file not found", 404) unless File.file?(path)
        begin
          raise Failure.new("#{url}: response exceeds #{limit} bytes") if File.size(path) > limit
          return File.read(path).to_slice.dup
        rescue ex : File::Error
          raise Failure.new("#{url}: #{ex.message}")
        end
      end

      executable = Process.executable_path
      name = {% if flag?(:win32) %} "iyi-fetch.exe" {% else %} "iyi-fetch" {% end %}
      helper = helper_path || (executable && File.join(File.dirname(executable), name))
      unless helper && File.file?(helper) && File.executable?(helper)
        raise ModError.new("iyi-fetch fetches https:// module proxies and is not at #{helper || "(unknown)"}, beside the compiler. Reinstall iyi (its package carries it), build it in a checkout with make iyi-fetch, or set IYI_PROXY=direct to fetch with git.")
      end
      output = IO::Memory.new
      errors = IO::Memory.new
      directory = File.tempname("iyi-fetch", nil, dir: Iyi::CacheDir.instance.dir)
      Dir.mkdir(directory, 0o700)
      path = File.join(directory, "download")
      begin
        args = ["--contract", "1", "--output", path, "--max-bytes", limit.to_s,
                "--idle-timeout-ms", IDLE_TIMEOUT_MS.to_s, "--deadline-ms", DEADLINE_MS.to_s,
                "--user-agent", "iyi/#{Iyi::Config.iyi_version}", "--", url]
        begin
          status = Process.run(helper, args, output: output, error: errors)
        rescue ex : File::Error
          raise ModError.new("iyi-fetch cannot be started at #{helper}: #{ex.message}; reinstall iyi or set IYI_PROXY=direct")
        end
        code = status.exit_code?
        if code == 64
          raise ModError.new("the helper at #{helper} does not speak this compiler's contract; reinstall iyi")
        elsif code == 1
          http_status = output.to_s.strip.to_i? || 0
          raise Failure.new("#{url}: #{errors.to_s.strip} (status #{http_status})", http_status)
        elsif code != 0
          raise Failure.new("#{url}: iyi-fetch exit #{code || "signal"}: #{errors.to_s.strip}")
        end
        File.read(path).to_slice.dup
      ensure
        File.delete?(path)
        Dir.delete(directory)
      end
    rescue ex : URI::Error
      raise Failure.new("invalid proxy URL: #{ex.message}")
    end
  end
end
