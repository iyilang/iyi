require "spec"
require "file_utils"
require "compiler/iyi/error"
require "compiler/iyi/util"
require "compiler/iyi/codegen/cache_dir"

# iyi: two builds and two rotations on one directory, each on a thread of its
# own, the way compilers sharing one cache meet: two self-host gates on one
# Windows runner share %LOCALAPPDATA%\iyi\cache. A rotation removes the
# build's directory (`CacheDir#remove`) whenever neither build holds it, while
# the builds make it and take its lock (`CacheDir#hold`) and the other
# rotation looks at it.
#
# Before the build and the rotation waited a removal out, this raised in
# every run: 44 to 57 times in 10 seconds on Windows 11, "Access is denied"
# for the lock or the directory a removal was in the middle of deleting
# (`#removing?`), and "File exists" for a directory made and removed between
# `Dir.mkdir_p`'s make and its look (`#make`) - 4 to 15 times in 3 seconds on
# Linux, which met only that one. Any one of the build's waits taken out,
# Windows still raised in every run, 1 to 49 times. The rotation's (`#look`)
# met its moment once in five 10-second runs; the examples after this one
# hold each Windows wait to a removal that lasts as long as they choose.
private ROUNDS = 3.seconds

{% if flag?(:win32) %}
  # Marks *path* for deletion the way every Windows delete did before POSIX
  # semantics (FileDispositionInfo): the name stays, refusing every open and
  # look with "Access is denied", until the returned handle is closed. The
  # moment a rotation's delete lasts, made as long as an example needs.
  private def delete_pending(path : String) : LibC::HANDLE
    handle = LibC.CreateFileW(Crystal::System.to_wstr(path), LibC::DELETE,
      LibC::FILE_SHARE_READ | LibC::FILE_SHARE_WRITE | LibC::FILE_SHARE_DELETE,
      nil, LibC::OPEN_EXISTING, LibC::FILE_FLAG_BACKUP_SEMANTICS, LibC::HANDLE.null)
    raise RuntimeError.from_winerror("CreateFileW") if handle == LibC::INVALID_HANDLE_VALUE
    delete = 1_u8
    if LibC.SetFileInformationByHandle(handle, LibC::FILE_INFO_BY_HANDLE_CLASS.new(4), pointerof(delete), 1) == 0
      raise RuntimeError.from_winerror("SetFileInformationByHandle")
    end
    handle
  end

  # Holds *path*'s removal open for a moment on a thread of its own, while
  # the caller's block asks for it.
  private def while_deleting(path : String, &)
    handle = delete_pending(path)
    expect_raises(File::AccessDeniedError) { File.info?(path) }
    finisher = Fiber::ExecutionContext::Isolated.new("finisher") do
      sleep 200.milliseconds
      LibC.CloseHandle(handle)
    end
    begin
      yield
    ensure
      finisher.wait
    end
  end
{% end %}

private def cache_root(name : String, &)
  root = File.join(Dir.tempdir, "#{name}-#{Process.pid}-#{Random.rand(1_000_000)}")
  Dir.mkdir_p(root)
  yield root
ensure
  FileUtils.rm_rf(root) if root
end

describe Iyi::CacheDir do
  it "holds a build's directory while other compilers' rotations remove it" do
    cache_root("cache-removed") do |root|
      build = File.join(root, "build")
      cache = Iyi::CacheDir.instance
      # The newer builds the rotation keeps, so it removes `build` whenever no
      # build holds it: newer than any `build` made while this runs.
      Iyi::CacheDir::KEPT.times do |i|
        newer = File.join(root, "newer-#{i}")
        Dir.mkdir_p(newer)
        File.touch(newer, Time.utc + 1.day)
      end

      stop = Atomic(Bool).new(false)
      holds = Atomic(Int32).new(0)
      raised = Atomic(Int32).new(0)
      # The first error each thread met, each thread writing only its own.
      firsts = Array(String?).new(4, nil)
      threads = Array.new(4) do |i|
        Fiber::ExecutionContext::Isolated.new("cache-#{i}") do
          until stop.get
            begin
              if i < 2
                cache.hold(build).close
                holds.add(1)
              else
                cache.cleanup(root)
              end
            rescue ex
              raised.add(1)
              firsts[i] ||= "#{i < 2 ? "hold" : "cleanup"}: #{ex.class}: #{ex.message}"
            end
          end
        end
      end

      begin
        sleep ROUNDS
      ensure
        stop.set(true)
        threads.each(&.wait)
      end

      holds.get.should be > 0
      raised.get.should eq(0), "#{raised.get} raised (#{holds.get} holds): #{firsts.compact}"
    end
  end

  {% if flag?(:win32) %}
    # The rotation looks at every directory before it chooses (`#look`).
    it "passes over a directory another rotation is removing" do
      cache_root("cache-look") do |root|
        going = File.join(root, "going")
        Dir.mkdir_p(going)
        while_deleting(going) { Iyi::CacheDir.instance.cleanup(root) }
        Dir.exists?(going).should be_false
      end
    end

    # `Dir.mkdir_p` looks first (`#make`).
    it "makes its directory once a removal of it has finished" do
      cache_root("cache-make") do |root|
        build = File.join(root, "build")
        Dir.mkdir_p(build)
        while_deleting(build) { Iyi::CacheDir.instance.hold(build).close }
        File.exists?(File.join(build, "compiler.lock")).should be_true
      end
    end

    # The open of the lock (`#hold`).
    it "takes its lock once a removal of it has finished" do
      cache_root("cache-lock") do |root|
        build = File.join(root, "build")
        lock = File.join(build, "compiler.lock")
        Dir.mkdir_p(build)
        File.write(lock, "")
        while_deleting(lock) { Iyi::CacheDir.instance.hold(build).close }
        File.exists?(lock).should be_true
      end
    end
  {% end %}
end
