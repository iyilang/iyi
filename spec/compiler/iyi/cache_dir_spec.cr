{% skip_file unless Fiber.has_constant?(:ExecutionContext) %}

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
# every run: 8 to 23 times in 3 seconds on Windows 11, "Access is denied"
# for the lock or the directory a removal was in the middle of deleting
# (`#removing?`), and "File exists" for a directory made and removed between
# `Dir.mkdir_p`'s make and its look (`#make`) - 4 to 15 times on Linux, which
# met only that one. Any one of the build's waits taken out, Windows still
# raised in every run, 1 to 24 times. The rotation's (`#look`) met its moment
# about once in 15 seconds; the examples after this one hold each Windows
# wait to a removal that lasts as long as they choose.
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
    begin
      expect_raises(File::AccessDeniedError) { File.info?(path) }
    rescue ex
      LibC.CloseHandle(handle)
      raise ex
    end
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

# iyi: asks, each time a removal deletes a lock (`CacheDir#delete_lock`),
# whether another opener could take that lock right then; only while
# `asking` is set, so every other example removes as the compiler does.
class Iyi::CacheDir
  class_property? asking = false
  class_getter deleted_held = [] of Bool

  private def delete_lock(lock : String) : Nil
    if self.class.asking?
      held = File.open(lock, "r") do |other|
        other.flock_exclusive(blocking: false)
        other.flock_unlock
        false
      rescue IO::Error
        true
      end
      self.class.deleted_held << held
    end
    previous_def
  end
end

describe Iyi::CacheDir do
  # A removal deletes the lock while it holds it (`#delete_lock`): a build
  # waiting on it can take nothing between the removal letting go and the
  # lock being gone.
  it "deletes a removed directory's lock while it still holds it" do
    cache_root("cache-order") do |root|
      Iyi::CacheDir::KEPT.times do |i|
        newer = File.join(root, "newer-#{i}")
        Dir.mkdir_p(newer)
        File.touch(newer, Time.utc + 1.day)
      end
      old = File.join(root, "old")
      Dir.mkdir_p(old)
      File.write(File.join(old, "program.o"), "")
      Iyi::CacheDir.deleted_held.clear
      Iyi::CacheDir.asking = true
      begin
        Iyi::CacheDir.instance.cleanup(root)
      ensure
        Iyi::CacheDir.asking = false
      end
      Iyi::CacheDir.deleted_held.should eq([true])
      # What it removed; the directory itself may outlast a scanner's look.
      File.exists?(File.join(old, "program.o")).should be_false
      File.exists?(File.join(old, "compiler.lock")).should be_false
    end
  end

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
        File.exists?(going).should be_false
      end
    end

    # And at every file at the root it keeps by its last use (`#cleanup_used`).
    it "passes over a reach verdict another rotation is removing" do
      cache_root("cache-used") do |root|
        verdict = File.join(root, "#{Iyi::CacheDir::REACH}going")
        File.write(verdict, "")
        while_deleting(verdict) { Iyi::CacheDir.instance.cleanup(root) }
        File.exists?(verdict).should be_false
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

    # The look at the lock it was given (`#hold`): a build waits on the lock,
    # and the removal that held it is deleting it as the build takes it. Were
    # the build late to wait, it meets the deletion at the open above instead,
    # and passes without asking this; it cannot fail a correct build.
    it "takes its lock again when the one it waited on is being removed" do
      cache_root("cache-waited") do |root|
        build = File.join(root, "build")
        lock = File.join(build, "compiler.lock")
        Dir.mkdir_p(build)
        answer = Channel(Exception?).new(1)
        started = Channel(Nil).new(1)
        handle = LibC::HANDLE.null
        waiter = nil
        begin
          File.open(lock, "a") do |removal|
            removal.flock_exclusive
            waiter = Fiber::ExecutionContext::Isolated.new("waiter") do
              started.send(nil)
              Iyi::CacheDir.instance.hold(build).close
              answer.send(nil)
            rescue ex
              answer.send(ex)
            end
            started.receive
            sleep 300.milliseconds # long enough to have opened the lock and be waiting
            handle = delete_pending(lock)
          end
          sleep 200.milliseconds
          LibC.CloseHandle(handle)
          handle = LibC::HANDLE.null
          select
          when given = answer.receive
            raise given if given
          when timeout(30.seconds)
            fail "the build was never given its lock"
          end
        ensure
          # On a red run too, so that the build is not still asking when the
          # directory goes.
          LibC.CloseHandle(handle) unless handle.null?
          waiter.try(&.wait)
        end
        File.exists?(lock).should be_true
      end
    end

    # And past `REMOVAL_WAITS` a denial is what it says: a removal that never
    # finishes is not waited for forever.
    it "gives up on a removal that does not finish" do
      cache_root("cache-stuck") do |root|
        build = File.join(root, "build")
        Dir.mkdir_p(build)
        handle = delete_pending(build)
        stuck = nil
        begin
          answer = Channel(Exception?).new(1)
          stuck = Fiber::ExecutionContext::Isolated.new("stuck") do
            Iyi::CacheDir.instance.hold(build).close
            answer.send(nil)
          rescue ex
            answer.send(ex)
          end
          select
          when given = answer.receive
            given.should be_a(File::AccessDeniedError)
          when timeout(60.seconds)
            fail "the build still waited a minute after the removal began"
          end
        ensure
          LibC.CloseHandle(handle)
          stuck.try(&.wait)
        end
      end
    end

    # Only that denial is waited for (`#removing?`): a lock another program
    # opened to itself answers ERROR_SHARING_VIOLATION, at once, as before.
    it "does not wait for a lock another program keeps to itself" do
      cache_root("cache-shared") do |root|
        build = File.join(root, "build")
        lock = File.join(build, "compiler.lock")
        Dir.mkdir_p(build)
        File.write(lock, "")
        handle = LibC.CreateFileW(Crystal::System.to_wstr(lock), LibC::GENERIC_READ, 0, nil,
          LibC::OPEN_EXISTING, 0, LibC::HANDLE.null)
        raise RuntimeError.from_winerror("CreateFileW") if handle == LibC::INVALID_HANDLE_VALUE
        begin
          started = Time.instant
          ex = expect_raises(File::Error) { Iyi::CacheDir.instance.hold(build) }
          ex.os_error.should eq(WinError::ERROR_SHARING_VIOLATION)
          # A wait is REMOVAL_WAITS sleeps, five seconds and more.
          (Time.instant - started).should be < 1.second
        ensure
          LibC.CloseHandle(handle)
        end
      end
    end
  {% end %}
end
