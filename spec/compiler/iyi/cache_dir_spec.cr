require "spec"
require "file_utils"
require "compiler/iyi/error"
require "compiler/iyi/util"
require "compiler/iyi/codegen/cache_dir"

# iyi: builds and rotations against each other, each on a thread of its own,
# the way two compilers sharing one cache meet: two self-host gates on one
# Windows runner share %LOCALAPPDATA%\iyi\cache. One rotation removes a build's
# directory while the build makes it and opens its lock (`CacheDir#hold`), and
# another rotation looks at the directory the first is removing.
#
# On Windows a name being removed answers "Access is denied" for a moment
# instead of "not found" (`CacheDir#removing?`), and both stopped there: two
# processes making a directory and opening its lock against one deleting
# them met it about 2,300 times each in 200,000 rounds. Elsewhere it is the
# rescues `#hold` already had, held to the same rule.
private ROUNDS = 3.seconds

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
