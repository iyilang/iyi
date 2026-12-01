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
# Windows still raised in every run, 1 to 49 times; the rotation's (`#look`)
# is the rarest, once in five 10-second runs, so Windows runs longer.
private ROUNDS = {{ flag?(:win32) ? 10 : 3 }}.seconds

describe Iyi::CacheDir do
  it "holds a build's directory while other compilers' rotations remove it" do
    root = File.join(Dir.tempdir, "cache-removed-#{Process.pid}-#{Random.rand(1_000_000)}")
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
      FileUtils.rm_rf(root)
    end

    holds.get.should be > 0
    raised.get.should eq(0), "#{raised.get} raised (#{holds.get} holds): #{firsts.compact}"
  end
end
