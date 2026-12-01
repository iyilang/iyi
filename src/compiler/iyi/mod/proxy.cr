require "file_utils"
require "file/tempfile"
require "uri"
require "./modfile"
require "../codegen/cache_dir"

module Iyi::Mod
  # Transport shared by module proxies and the checksum database.
  module Proxy
    # Per-object caps passed as --max-bytes: Go's 500 MiB for a module zip
    # (modzip.MaxZipFile) and 16 MiB for a manifest (MaxGoMod); a version
    # list, `.info`, a log lookup or tile gets 1 MiB.
    DEFAULT_LIMIT =   1_048_576_i64
    ZIP_LIMIT     = 524_288_000_i64
    MOD_LIMIT     =  16_777_216_i64
    # A stall ends a fetch after 30 s. The deadline bounds the whole fetch,
    # redirects and a proxy's CONNECT included; 30 minutes lets a 500 MiB
    # zip arrive at 300 KB/s.
    IDLE_TIMEOUT_MS =    30_000
    DEADLINE_MS     = 1_800_000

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

    # Match Go's path globs against a whole path prefix. As in Go, one
    # trailing `/` is dropped, so `corp.example/` still names corp.example.
    def self.matches?(path : String, patterns : String) : Bool
      parts = path.split('/')
      patterns.split(',').any? do |pattern|
        pattern = pattern.rchop('/')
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

    # An empty IYI_NOPROXY or IYI_NOSUMDB is unset, as GONOPROXY and
    # GONOSUMDB are: it falls back to IYI_PRIVATE instead of making every
    # module public.
    def self.private?(path : String, variable : String) : Bool
      patterns = ENV[variable]?.presence || ENV["IYI_PRIVATE"]? || ""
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
          size = File.size(path)
          raise Failure.new("#{url}: response exceeds #{limit} bytes") if size > limit
          return read_whole(path, size)
        rescue ex : IO::Error
          raise Failure.new("#{url}: #{ex.message}")
        end
      end

      executable = Process.executable_path
      name = {% if flag?(:win32) %} "iyi-fetch.exe" {% else %} "iyi-fetch" {% end %}
      helper = helper_path || (executable && File.join(File.dirname(executable), name))
      unless helper && File.file?(helper) && File::Info.executable?(helper)
        raise ModError.new("iyi-fetch fetches https:// module proxies and is not at #{helper || "(unknown)"}, beside the compiler. Reinstall iyi (its package carries it), build it in a checkout with make iyi-fetch, or set IYI_PROXY=direct to fetch with git.")
      end
      output = IO::Memory.new
      errors = IO::Memory.new
      directory = File.tempname("iyi-fetch", nil, dir: Iyi::CacheDir.instance.dir)
      Dir.mkdir(directory, 0o700)
      path = File.join(directory, "download")
      begin
        # Contract 1: no content encoding is asked for, so the cap counts
        # the bytes on the wire, and the body appears at *path* only once
        # whole (as `download.partial` until then).
        args = ["--contract", "1", "--output", path, "--max-bytes", limit.to_s,
                "--idle-timeout-ms", IDLE_TIMEOUT_MS.to_s, "--deadline-ms", DEADLINE_MS.to_s,
                "--user-agent", "iyi/#{Iyi::Config.iyi_version}", "--", url]
        begin
          status = Process.run(helper, args, output: output, error: errors)
        rescue ex : File::Error
          raise ModError.new("iyi-fetch cannot be started at #{helper}: #{ex.message}; reinstall iyi or set IYI_PROXY=direct")
        end
        said = output.to_s.strip
        # The helper's error line may name a proxy's host and port, never
        # its credentials.
        why = errors.to_s.strip
        # Exits 1 (an HTTP status), 2 (a failed fetch) and 3 (over the cap)
        # are the fetch's; IYI_PROXY's `,` and `|` decide what follows them.
        # Every other answer - 64, a panic, a signal, exit 0 without a whole
        # body - is a broken installation, never a missing module.
        case code = status.exit_code?
        when 0
          size = File.file?(path) ? File.size(path) : nil
          unless said == "200" && size && size <= limit
            raise ModError.new("iyi-fetch at #{helper} exited 0 without a whole body of at most #{limit} bytes; reinstall iyi")
          end
          read_whole(path, size)
        when 1
          http_status = said.to_i?
          unless http_status && (100..599).includes?(http_status) && http_status != 200
            raise ModError.new("iyi-fetch at #{helper} exited 1 without an HTTP status: #{why}; reinstall iyi")
          end
          raise Failure.new("#{url}: #{why} (status #{http_status})", http_status)
        when 2, 3
          raise Failure.new("#{url}: #{why} (iyi-fetch exit #{code})")
        when 64
          raise ModError.new("iyi-fetch at #{helper} refused its arguments or found its output taken (exit 64): #{why}; reinstall iyi")
        else
          raise ModError.new("iyi-fetch at #{helper} failed (#{code ? "exit #{code}" : "killed by a signal"}): #{why}; reinstall iyi")
        end
      ensure
        # After any exit, what the helper left - a `.partial` a panic or a
        # kill stranded included - goes with the directory.
        FileUtils.rm_rf(directory)
      end
    rescue ex : URI::Error
      raise Failure.new("invalid proxy URL: #{ex.message}")
    end

    # One copy in memory: the file is read into the buffer that is returned.
    private def self.read_whole(path : String, size : Int64) : Bytes
      bytes = Bytes.new(size)
      File.open(path, "rb") { |io| io.read_fully(bytes) }
      bytes
    end
  end
end
