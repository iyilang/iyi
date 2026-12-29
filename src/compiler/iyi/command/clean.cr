class Iyi::Command
  private def clean
    dry_run = false
    options.each do |option|
      case option
      when "-h", "--help"
        puts "Usage: iyi clean [--dry-run]"
        puts "Remove unchanged executables recorded by iyi build from this directory and stored under it."
        puts "Use --dry-run to list them. Missing cache records leave executables in place."
        exit
      when "--dry-run"
        dry_run = true
      else
        abort! "clean: unexpected argument #{option}", :USAGE_ERROR
      end
    end

    cache = Iyi.glob_root(CacheDir.instance.dir)
    Dir.glob(cache.join("*", "up-to-date-*.json")).sort.each do |path|
      next if File.symlink?(path) || File.symlink?(File.dirname(path))
      next unless output = UpToDate.cleanable_output(path)
      File.delete(output) unless dry_run
      puts "#{dry_run ? "Would remove" : "Removed"} #{Iyi.relative_filename(output)}"
    end
  rescue ex : IO::Error
    abort! "clean: #{ex.message}", :CODE_ERROR
  end
end
