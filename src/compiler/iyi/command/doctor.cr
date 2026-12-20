class Iyi::Command
  private def doctor
    if options == ["--help"] || options == ["-h"]
      puts "Usage: iyi doctor"
      puts "Check the prelude and cache, then compile and link a temporary program."
      exit
    end
    abort! "doctor takes no arguments", :USAGE_ERROR unless options.empty?

    puts "iyi #{Config.iyi_version}"
    prelude = IyiPath.default_paths.map { |dir| File.join(dir, "iyi", "prelude.iyi") }.find { |path| File.file?(path) }
    abort! "doctor: cannot find iyi/prelude.iyi. Check IYI_PATH.", :CODE_ERROR unless prelude
    puts "Prelude: #{prelude}"
    cache = CacheDir.instance.dir
    abort! "doctor: cannot write to #{cache}. Check IYI_CACHE_DIR.", :CODE_ERROR unless Iyi.writable_directory?(cache)
    puts "Cache: #{cache}"

    compiler = Process.executable_path || abort!("doctor: cannot locate compiler", :CODE_ERROR)
    work = File.tempname("iyi-doctor", nil)
    Dir.mkdir(work)
    begin
      source = File.join(work, "main.iyi")
      File.write(source, "module main\nputs 1\n")
      result = Process.run(compiler, ["build", source, "-o", File.join(work, "main")], error: STDERR, output: STDERR)
      abort! "doctor: native build failed. Check the compiler and linker output above.", :CODE_ERROR unless result.success?
      puts "Native build: OK"
    ensure
      FileUtils.rm_rf(work)
    end
  rescue ex : IO::Error
    abort! "doctor: #{ex.message}", :CODE_ERROR
  end
end
