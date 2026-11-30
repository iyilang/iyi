require "file/tempfile"
require "uri"
require "./modfile"

module Iyi::Mod
  # Transport shared by module proxies and the checksum database. No shell is
  # involved: the complete URL is an argument after curl's option terminator.
  module Proxy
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
            return fetch("#{source.location.rstrip('/')}/#{escape(path)}/#{suffix}")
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

    def self.fetch(url : String) : Bytes
      uri = URI.parse(url)
      unless {"https", "file"}.includes?(uri.scheme) && !uri.user && !uri.password && !uri.fragment && !uri.query
        raise Failure.new("unsupported URL #{url.inspect}; use https or file")
      end
      output = IO::Memory.new
      errors = IO::Memory.new
      file = File.tempfile("iyi-proxy-", ".download")
      begin
        file.close
        # -q first: no ~/.curlrc may add options. No --compressed: without
        # Accept-Encoding the bytes on the wire are the bytes kept, so
        # --max-filesize bounds what is read, not a compressed stand-in. A
        # stalled or endless transfer is cut off rather than waited on.
        args = ["-q", "--fail", "--silent", "--show-error", "--location", "--max-redirs", "10",
                "--proto", "=https,file", "--proto-redir", "=https", "--max-filesize", "524288000",
                "--connect-timeout", "30", "--speed-limit", "1024", "--speed-time", "60", "--max-time", "1800",
                "--output", file.path, "--write-out", "%{http_code}", "--", url]
        begin
          status = Process.run("curl", args, output: output, error: errors)
        rescue ex : File::NotFoundError
          raise Failure.new("curl is required for a proxy; set IYI_PROXY=direct to use git")
        end
        code = output.to_s.to_i? || 0
        unless status.success?
          code = 404 if uri.scheme == "file" && status.exit_code == 37
          raise Failure.new("#{url}: #{errors.to_s.strip} (status #{code})", code)
        end
        size = File.size(file.path)
        raise Failure.new("#{url}: response exceeds 500 MiB") if size > 500_i64 * 1024 * 1024
        # One copy in memory: read into the buffer that is returned.
        bytes = Bytes.new(size)
        File.open(file.path, "rb") { |io| io.read_fully(bytes) }
        bytes
      ensure
        File.delete?(file.path)
      end
    rescue ex : URI::Error
      raise Failure.new("invalid proxy URL: #{ex.message}")
    end
  end
end
