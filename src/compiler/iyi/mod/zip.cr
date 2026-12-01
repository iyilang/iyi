require "file_utils"
require "./modfile"

module Iyi::Mod
  # The module archive is a ZIP of stored files, rooted at path@version.
  # It never contains links, devices or paths outside that root.
  module Zip
    LIMIT     = 500_i64 * 1024 * 1024
    MOD_LIMIT = 16_i64 * 1024 * 1024
    # The format's own entry count, enforced while reading rather than
    # only from the end record, and a depth no checkout plausibly needs.
    MAX_FILES = 65535
    MAX_DEPTH =   100
    # Go's module.CheckFilePath refuses these as a name's part before its
    # first dot, in any case: Windows treats them as devices.
    WINDOWS_NAMES = %w(CON PRN AUX NUL COM1 COM2 COM3 COM4 COM5 COM6 COM7 COM8 COM9
      LPT1 LPT2 LPT3 LPT4 LPT5 LPT6 LPT7 LPT8 LPT9)
    LOCAL      = 0x04034b50_u32
    CENTRAL    = 0x02014b50_u32
    END_RECORD = 0x06054b50_u32
    CRC_TABLE  = Array(UInt32).new(256) do |i|
      value = i.to_u32
      8.times { value = (value & 1) == 1 ? (value >> 1) ^ 0xedb88320_u32 : value >> 1 }
      value
    end

    record Entry, name : String, crc : UInt32, size : UInt32, offset : UInt32

    private def self.crc32(data : Bytes) : UInt32
      crc = 0xffffffff_u32
      data.each do |byte|
        crc = (crc >> 8) ^ CRC_TABLE[((crc ^ byte.to_u32) & 0xff).to_i]
      end
      crc ^ 0xffffffff_u32
    end

    private def self.u16(io : IO, value : Int) : Nil
      io.write_bytes(value.to_u16, IO::ByteFormat::LittleEndian)
    end

    private def self.u32(io : IO, value : Int) : Nil
      io.write_bytes(value.to_u32, IO::ByteFormat::LittleEndian)
    end

    private def self.files(root : String, prefix : String, result : Array(String)) : Nil
      Dir.children(File.join(root, prefix)).sort.each do |name|
        relative = prefix.empty? ? name : "#{prefix}/#{name}"
        path = File.join(root, relative)
        raise ModError.new("zip: symlink is not a checkout file: #{relative}") if File.symlink?(path)
        if Dir.exists?(path)
          files(root, relative, result)
        elsif File.file?(path)
          result << relative
        else
          raise ModError.new("zip: not a regular file: #{relative}")
        end
      end
    end

    # A name Windows cannot hold as written: a device name, a trailing dot
    # or space (dropped by Windows, so two names become one), or an 8.3
    # short name such as GIT~1, which can alias another file.
    private def self.windows_unsafe?(part : String) : Bool
      return true if part.ends_with?('.') || part.ends_with?(' ')
      short = part.split('.', 2).first
      return true if WINDOWS_NAMES.any? { |name| name.compare(short, case_insensitive: true) == 0 }
      if tilde = short.rindex('~')
        suffix = short[(tilde + 1)..]
        return true if !suffix.empty? && suffix.each_char.all?(&.ascii_number?)
      end
      false
    end

    private def self.check_name(relative : String, seen : Hash(String, String)) : Nil
      parts = relative.split('/')
      if relative.empty? || relative.includes?('\\') || relative.includes?(':') || relative.includes?('\0') ||
         relative.includes?('\n') || relative.includes?('\r') ||
         parts.any? { |part| part.empty? || part == "." || part == ".." || part.downcase == ".git" }
        raise ModError.new("zip: unsafe path #{relative.inspect}")
      end
      raise ModError.new("zip: path too deep #{relative.inspect}") if parts.size > MAX_DEPTH
      if parts.any? { |part| windows_unsafe?(part) }
        raise ModError.new("zip: name Windows cannot hold #{relative.inspect}")
      end
      # Record every prefix, so A/x and a/y cannot coexist on case-folding
      # filesystems. A file cannot also be a parent of another file.
      parts.each_index do |i|
        prefix = parts[0..i].join('/')
        folded = prefix.downcase
        marker = i == parts.size - 1 ? "f:" : "d:"
        other = i == parts.size - 1 ? "d:" : "f:"
        raise ModError.new("zip: path collision #{relative.inspect}") if seen.has_key?(other + folded)
        if previous = seen[marker + folded]?
          if previous != prefix || i == parts.size - 1
            raise ModError.new("zip: duplicate or case-colliding path #{relative.inspect}")
          end
        else
          seen[marker + folded] = prefix
        end
      end
    end

    def self.write(root : String, path : String, version : String, output : String) : Nil
      names = [] of String
      files(root, "", names)
      raise ModError.new("zip: too many files") if names.size > 65535
      seen = {} of String => String
      entries = [] of Entry
      total = 0_i64
      File.open(output, "wb") do |io|
        names.sort.each do |relative|
          check_name(relative, seen)
          name = "#{path}@#{version}/#{relative}"
          raise ModError.new("zip: filename too long") if name.bytesize > 65535
          size = File.size(File.join(root, relative))
          total += size
          raise ModError.new("zip: module exceeds size limit") if total > LIMIT || (relative == "iyi.mod" && size > MOD_LIMIT)
          data = File.read(File.join(root, relative)).to_slice
          crc = crc32(data)
          entries << Entry.new(name, crc, size.to_u32, io.pos.to_u32)
          u32(io, LOCAL); u16(io, 20); u16(io, 0x800); u16(io, 0)
          u16(io, 0); u16(io, 0x21); u32(io, crc); u32(io, size); u32(io, size)
          u16(io, name.bytesize); u16(io, 0); io << name; io.write(data)
        end
        start = io.pos
        entries.each do |entry|
          u32(io, CENTRAL); u16(io, 0x0314); u16(io, 20); u16(io, 0x800); u16(io, 0)
          u16(io, 0); u16(io, 0x21); u32(io, entry.crc); u32(io, entry.size); u32(io, entry.size)
          u16(io, entry.name.bytesize); u16(io, 0); u16(io, 0); u16(io, 0); u16(io, 0)
          u32(io, 0o100644_u32 << 16); u32(io, entry.offset); io << entry.name
        end
        length = io.pos - start
        u32(io, END_RECORD); u16(io, 0); u16(io, 0); u16(io, entries.size); u16(io, entries.size)
        u32(io, length); u32(io, start); u16(io, 0)
        raise ModError.new("zip: archive exceeds size limit") if io.pos > LIMIT
      end
    end

    private def self.r16(io : IO) : UInt16
      io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
    end

    private def self.read_string(io : IO, size : Int) : String
      bytes = Bytes.new(size)
      io.read_fully(bytes)
      String.new(bytes)
    end

    private def self.r32(io : IO) : UInt32
      io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
    end

    # Only local headers followed by their central directory and end record
    # are accepted. Every central entry must describe exactly one local entry.
    def self.extract(archive : String, path : String, version : String, target : String) : Nil
      raise ModError.new("zip: archive exceeds size limit") if File.size(archive) > LIMIT
      entries = [] of Entry
      seen = {} of String => String
      total = 0_i64
      prefix = "#{path}@#{version}/"
      Dir.mkdir(target)
      File.open(archive, "rb") do |io|
        loop do
          offset = io.pos
          signature = r32(io)
          break if signature == CENTRAL
          raise ModError.new("zip: malformed local header") unless signature == LOCAL
          raise ModError.new("zip: too many files") if entries.size >= MAX_FILES
          r16(io); flags = r16(io); method = r16(io); r16(io); r16(io)
          crc = r32(io); compressed = r32(io); size = r32(io)
          name_size = r16(io); extra_size = r16(io)
          unless (flags & ~0x800) == 0 && method == 0 && compressed == size
            raise ModError.new("zip: only stored files with known sizes are supported")
          end
          name = read_string(io, name_size)
          raise ModError.new("zip: invalid entry name") unless name.valid_encoding? && name.starts_with?(prefix)
          relative = name[prefix.size..]
          check_name(relative, seen)
          io.skip(extra_size)
          total += size
          raise ModError.new("zip: module exceeds size limit") if total > LIMIT || (relative == "iyi.mod" && size > MOD_LIMIT)
          raise ModError.new("zip: file exceeds archive") if io.pos + size > File.size(archive)
          data = Bytes.new(size)
          io.read_fully(data)
          raise ModError.new("zip: checksum mismatch for #{relative}") unless crc32(data) == crc
          output = File.join(target, relative)
          Dir.mkdir_p(File.dirname(output))
          File.write(output, data)
          entries << Entry.new(name, crc, size, offset.to_u32)
        end
        central_start = io.pos - 4
        entries.each_with_index do |entry, index|
          raise ModError.new("zip: missing central directory") unless index == 0 || r32(io) == CENTRAL
          r16(io); r16(io); flags = r16(io); method = r16(io); r16(io); r16(io)
          crc = r32(io); compressed = r32(io); size = r32(io)
          name_size = r16(io); extra_size = r16(io); comment_size = r16(io)
          disk = r16(io); r16(io); mode = r32(io); offset = r32(io)
          name = read_string(io, name_size)
          io.skip(extra_size + comment_size)
          unless flags & ~0x800 == 0 && method == 0 && disk == 0 && name == entry.name &&
                 crc == entry.crc && size == entry.size && compressed == size && offset == entry.offset &&
                 (mode >> 16 & 0o170000).in?(0, 0o100000)
            raise ModError.new("zip: central directory disagrees for #{entry.name}")
          end
        end
        central_size = io.pos - central_start
        raise ModError.new("zip: missing end record") unless r32(io) == END_RECORD
        disk = r16(io); start_disk = r16(io); disk_count = r16(io); count = r16(io)
        size = r32(io); start = r32(io); comment = r16(io)
        unless disk == 0 && start_disk == 0 && disk_count == entries.size && count == entries.size &&
               size == central_size && start == central_start && io.pos + comment == File.size(archive)
          raise ModError.new("zip: invalid end record")
        end
      end
    rescue ex : IO::EOFError
      raise ModError.new("zip: truncated archive")
    end
  end
end
