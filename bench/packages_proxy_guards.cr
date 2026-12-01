# The security guards of the module proxy client, each asked directly.
# bench/packages_proxy_mutations.sh builds this once against the real
# sources, where every check must hold, and once per mutation that deletes
# one guard, where the check naming that guard must not.
#
#   packages_proxy_guards WORKDIR
#
# Exit 0: every guard held. Exit 1: a guard did not hold, named on stderr.
# Exit 2: the harness itself could not run a check; that is not a verdict.
require "digest/crc32"
require "file_utils"

# The module code names the program in its messages; the command driver it
# would ask is the whole compiler, which this harness does not need.
class Iyi::Command
  def self.program_name : String
    "iyi"
  end
end

require "../src/compiler/iyi/config"
require "../src/compiler/iyi/util"
require "../src/compiler/iyi/mod/resolver"
require "../src/compiler/iyi/mod/fetcher"
require "../src/compiler/iyi/mod/sum"

WORK = ARGV[0]? || abort("usage: packages_proxy_guards WORKDIR", 2)
LOG  = File.join(WORK, "network.log")
# A real verifier key: the checks below fail before any signature is read,
# so the key only has to parse.
KEY = "sum.golang.org+033de0ae+Ac4zctda0e5eza+HJyk9SxEdh+s3Ux18htTTAD8OuAn8"

alias ModError = Iyi::Mod::ModError

# Every network tool the client may reach logs its arguments here. The
# iyi-fetch stand-in sits beside this program, where the client looks for
# the helper, and answers by the host it is given as contract 1 does; a
# second one on PATH logs `hijacked` if the client ever takes it. file://
# URLs the client reads itself. git always fails after logging.
def shims : String
  dir = File.join(WORK, "shims")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "git"), "#!/bin/sh\necho \"git $*\" >> '#{LOG}'\nexit 1\n")
  File.write(File.join(dir, "iyi-fetch"), "#!/bin/sh\necho \"hijacked $*\" >> '#{LOG}'\nwhile [ \"$1\" != --output ]; do shift; done\nprintf 'v1.0.0\\n' > \"$2\"\necho 200\n")
  helper = File.join(File.dirname(Process.executable_path || abort("no executable path", 2)), "iyi-fetch")
  File.write(helper, <<-SH)
    #!/bin/sh
    echo "iyi-fetch $*" >> '#{LOG}'
    out=""
    url=""
    prev=""
    for arg in "$@"; do
      [ "$prev" = "--output" ] && out="$arg"
      [ "$prev" = "--" ] && url="$arg"
      prev="$arg"
    done
    case "$url" in
      *status404.invalid*) echo 404; exit 1 ;;
      *status410.invalid*) echo 410; exit 1 ;;
      *status403.invalid*) echo 403; exit 1 ;;
      *status500.invalid*) echo 500; exit 1 ;;
      *crash.invalid*) exit 42 ;;
      *panic.invalid*) printf part > "$out.partial"; exit 1 ;;
      *stranded.invalid*) printf part > "$out.partial"; echo 'iyi-fetch: stranded' >&2; exit 2 ;;
      *huge.invalid*) head -c 2097152 /dev/zero > "$out"; echo 200; exit 0 ;;
      *good.invalid*) printf 'v1.0.0\\n' > "$out"; echo 200; exit 0 ;;
    esac
    exit 2
    SH
  File.chmod(File.join(dir, "git"), 0o755)
  File.chmod(File.join(dir, "iyi-fetch"), 0o755)
  File.chmod(helper, 0o755)
  dir
end

SHIMS = shims
ENV["PATH"] = "#{SHIMS}:#{ENV["PATH"]?}"
ENV["IYI_CACHE_DIR"] = File.join(WORK, "cache")
ENV["IYI_MOD_MIRROR"] = File.join(WORK, "mirror")
ENV["GIT_TERMINAL_PROMPT"] = "0"

def network : String
  File.exists?(LOG) ? File.read(LOG) : ""
end

def env(values : Hash(String, String?), &)
  keys = %w(IYI_PROXY IYI_SUMDB IYI_PRIVATE IYI_NOPROXY IYI_NOSUMDB)
  saved = keys.to_h { |key| {key, ENV[key]?} }
  keys.each { |key| ENV.delete(key) }
  values.each { |key, value| value ? (ENV[key] = value) : ENV.delete(key) }
  File.delete?(LOG)
  yield
ensure
  saved.try &.each { |key, value| value ? (ENV[key] = value) : ENV.delete(key) }
end

# True when *block* raised a ModError whose message matches *pattern*.
def refused?(pattern : Regex, &) : Bool
  yield
  false
rescue ex : ModError
  !!(ex.message.to_s =~ pattern)
end

def zip(entries : Array({String, String, UInt32})) : String
  path = File.join(WORK, "archive-#{Random.new.hex(6)}.zip")
  offsets = [] of UInt32
  File.open(path, "wb") do |io|
    w16 = ->(v : Int32) { io.write_bytes(v.to_u16!, IO::ByteFormat::LittleEndian) }
    w32 = ->(v : UInt32) { io.write_bytes(v, IO::ByteFormat::LittleEndian) }
    entries.each do |(name, data, _)|
      offsets << io.pos.to_u32
      crc = Digest::CRC32.checksum(data.to_slice)
      w32.call(0x04034b50_u32); w16.call(20); w16.call(0x800); w16.call(0); w16.call(0); w16.call(0x21)
      w32.call(crc); w32.call(data.bytesize.to_u32); w32.call(data.bytesize.to_u32)
      w16.call(name.bytesize); w16.call(0); io << name << data
    end
    start = io.pos
    entries.each_with_index do |(name, data, mode), i|
      crc = Digest::CRC32.checksum(data.to_slice)
      w32.call(0x02014b50_u32); w16.call(0x0314); w16.call(20); w16.call(0x800); w16.call(0); w16.call(0); w16.call(0x21)
      w32.call(crc); w32.call(data.bytesize.to_u32); w32.call(data.bytesize.to_u32)
      w16.call(name.bytesize); w16.call(0); w16.call(0); w16.call(0); w16.call(0)
      w32.call(mode << 16); w32.call(offsets[i]); io << name
    end
    size = io.pos - start
    w32.call(0x06054b50_u32); w16.call(0); w16.call(0); w16.call(entries.size); w16.call(entries.size)
    w32.call(size.to_u32); w32.call(start.to_u32); w16.call(0)
  end
  path
end

def extract_refused?(entries : Array({String, String, UInt32}), pattern : Regex, path = "example.test/m", version = "v1.0.0") : Bool
  target = File.join(WORK, "extract-#{Random.new.hex(6)}")
  archive = zip(entries)
  refused?(pattern) { Iyi::Mod::Zip.extract(archive, path, version, target) }
ensure
  FileUtils.rm_rf(target) if target
end

REGULAR = 0o100644_u32
PREFIX  = "example.test/m@v1.0.0/"
V1      = SemanticVersion.parse("1.0.0")

def sel(path : String) : Iyi::Mod::Selection
  Iyi::Mod::Selection.new(path, V1)
end

def project : String
  dir = File.join(WORK, "project-#{Random.new.hex(6)}")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "iyi.mod"), "module example.test/app\n")
  dir
end

def tree : String
  dir = File.join(WORK, "tree-#{Random.new.hex(6)}")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "iyi.mod"), "module example.test/m\n")
  File.write(File.join(dir, "m.iyi"), "module m\n")
  dir
end

CHECKS = {
  "zip-traversal" => -> {
    escape = File.join(WORK, "escape.txt")
    File.delete?(escape)
    refused = extract_refused?([{"#{PREFIX}iyi.mod", "module example.test/m\n", REGULAR},
                                {"#{PREFIX}../escape.txt", "outside\n", REGULAR}], /unsafe path/)
    refused && !File.exists?(escape)
  },
  "zip-prefix" => -> {
    extract_refused?([{"#{PREFIX}iyi.mod", "module example.test/m\n", REGULAR},
                      {"example.test/n@v1.0.0/x", "other module\n", REGULAR}], /invalid entry name/)
  },
  "zip-format" => -> {
    extract_refused?([{"#{PREFIX}link", "iyi.mod", 0o120777_u32}], /central directory disagrees/) &&
    extract_refused?([{"#{PREFIX}a.iyi", "1", REGULAR}, {"#{PREFIX}a.iyi", "2", REGULAR}], /duplicate/) &&
    extract_refused?([{"#{PREFIX}A.iyi", "1", REGULAR}, {"#{PREFIX}a.iyi", "2", REGULAR}], /case-colliding/) &&
    extract_refused?([{"#{PREFIX}Dir/x", "1", REGULAR}, {"#{PREFIX}dir/y", "2", REGULAR}], /case-colliding/) &&
    extract_refused?([{"#{PREFIX}.git/config", "1", REGULAR}], /unsafe path/) &&
    extract_refused?([{"#{PREFIX}iyi.mod", "x" * (16 * 1024 * 1024 + 1), REGULAR}], /size limit/)
  },
  "tree-hash-compare" => -> {
    dir = project
    File.write(File.join(dir, "iyi.sum"), "example.test/m v1.0.0 h2:#{"0" * 64}\n")
    checker = Iyi::Mod::Sum.checker(dir, IO::Memory.new)
    source = tree
    refused?(/example.test\/m v1.0.0/) { checker.tree(sel("example.test/m"), source) }
  },
  "manifest-hash-compare" => -> {
    dir = project
    File.write(File.join(dir, "iyi.sum"), "example.test/m v1.0.0/iyi.mod h2:#{"0" * 64}\n")
    checker = Iyi::Mod::Sum.checker(dir, IO::Memory.new)
    refused?(/iyi.mod/) { checker.manifest(sel("example.test/m"), "module example.test/m\n") }
  },
  "sumdb-tree-call" => -> {
    env({"IYI_SUMDB" => "#{KEY} file://#{WORK}/no-sumdb"}) do
      checker = Iyi::Mod::Sum.checker(project, IO::Memory.new)
      source = tree
      refused?(/SECURITY/) { checker.tree(sel("example.test/m"), source) }
    end
  },
  "sumdb-manifest-call" => -> {
    env({"IYI_SUMDB" => "#{KEY} file://#{WORK}/no-sumdb"}) do
      checker = Iyi::Mod::Sum.checker(project, IO::Memory.new)
      refused?(/SECURITY/) { checker.manifest(sel("example.test/m"), "module example.test/m\n") }
    end
  },
  "private-no-proxy-request" => -> {
    env({"IYI_PROXY" => "https://good.invalid", "IYI_PRIVATE" => "example.test/team"}) do
      Iyi::Mod::Proxy.get("example.test/team/p", "@v/list").nil? && network.empty?
    end
  },
  "private-no-sumdb-request" => -> {
    env({"IYI_SUMDB" => "#{KEY} https://good.invalid", "IYI_PRIVATE" => "example.test/team"}) do
      # A private path returns without a request; one that is asked fails on
      # the shim's answer, and the request in the log is the verdict.
      quiet = !refused?(/./) { Iyi::Mod::SumDB::Transport.verify("example.test/team/p", "v1.0.0", "h2:#{"0" * 64}", false) }
      quiet && network.empty?
    end
  },
  "private-trailing-slash" => -> {
    env({"IYI_PROXY" => "https://good.invalid", "IYI_PRIVATE" => "example.test/team/"}) do
      Iyi::Mod::Proxy.get("example.test/team/p", "@v/list").nil? && network.empty?
    end
  },
  "private-empty-noproxy" => -> {
    env({"IYI_PROXY" => "https://good.invalid", "IYI_PRIVATE" => "example.test/team", "IYI_NOPROXY" => ""}) do
      Iyi::Mod::Proxy.get("example.test/team/p", "@v/list").nil? && network.empty?
    end
  },
  "private-prefix-only" => -> {
    env({"IYI_PROXY" => "https://good.invalid", "IYI_PRIVATE" => "example.test/team"}) do
      !Iyi::Mod::Proxy.get("example.test/teams/p", "@v/list").nil? && network.includes?("good.invalid")
    end
  },
  "fallback-status" => -> {
    get = ->(list : String) { env({"IYI_PROXY" => list}) { {Iyi::Mod::Proxy.get("example.test/m", "@v/list"), network} } }
    good = "https://good.invalid"
    comma500 = refused?(/status 500/) { get.call("https://status500.invalid,#{good}") }
    comma403 = refused?(/status 403/) { get.call("https://status403.invalid,#{good}") }
    stopped = env({"IYI_PROXY" => "https://status500.invalid,#{good}"}) do
      refused?(/status 500/) { Iyi::Mod::Proxy.get("example.test/m", "@v/list") } && !network.includes?("good.invalid")
    end
    comma404 = get.call("https://status404.invalid,#{good}")[0].try { |b| String.new(b) } == "v1.0.0\n"
    comma410 = get.call("https://status410.invalid,#{good}")[0].try { |b| String.new(b) } == "v1.0.0\n"
    pipe500 = get.call("https://status500.invalid|#{good}")[0].try { |b| String.new(b) } == "v1.0.0\n"
    comma500 && comma403 && stopped && comma404 && comma410 && pipe500
  },
  "off-no-network" => -> {
    env({"IYI_PROXY" => "off"}) do
      cold = refused?(/IYI_PROXY=off/) { Iyi::Mod::Fetcher.checkout("example.test/cold", V1) { } } &&
             refused?(/IYI_PROXY=off/) { Iyi::Mod::Fetcher.manifest("example.test/cold", V1) { } } &&
             refused?(/IYI_PROXY=off/) { Iyi::Mod::Fetcher.versions("example.test/cold") } &&
             refused?(/IYI_PROXY=off/) { Iyi::Mod::Fetcher.latest("example.test/cold") }
      cold && network.empty?
    end
  },
  "off-warm-cache" => -> {
    archive = zip([{"example.test/warm@v1.0.0/iyi.mod", "module example.test/warm\n", REGULAR}])
    cached = Iyi::Mod::Fetcher.download_path("example.test/warm", V1, "zip")
    Dir.mkdir_p(File.dirname(cached))
    FileUtils.cp(archive, cached)
    env({"IYI_PROXY" => "off"}) do
      dir = Iyi::Mod::Fetcher.checkout("example.test/warm", V1) { }
      File.read(File.join(dir, "iyi.mod")) == "module example.test/warm\n" && network.empty?
    end
  },
  "case-escape" => -> {
    escape = Iyi::Mod::Proxy.escape("example.test/Team/Mod")
    unescapable = refused?(/not a module path/) { Iyi::Mod::ModFile.parse("module example.test/!team\n", "check") }
    upper = Iyi::Mod::Fetcher.cache_target("example.test/Team", V1)
    lower = Iyi::Mod::Fetcher.cache_target("example.test/team", V1)
    escape == "example.test/!team/!mod" && unescapable && upper.downcase != lower.downcase &&
    Iyi::Mod::Fetcher.download_path("example.test/Team", V1, "zip").ends_with?("example.test/!team/@v/v1.0.0.zip")
  },
  # IYI_PROXY=off still fetches a private path directly, as Go's implicit
  # "noproxy" entry does; pinned so a change to it is deliberate.
  "off-private-direct" => -> {
    env({"IYI_PROXY" => "off", "IYI_PRIVATE" => "example.test/team"}) do
      refused?(/cannot fetch/) { Iyi::Mod::Fetcher.checkout("example.test/team/direct", V1) { } } &&
        network.includes?("git clone") && !network.includes?("iyi-fetch")
    end
  },
  # A fetched tree, zip or manifest that its check refuses stays out of
  # the cache, so a later project with no iyi.sum line cannot read it.
  "staged-verification" => -> {
    path = "example.test/staged"
    served = File.join(WORK, "proxy", path, "@v")
    Dir.mkdir_p(served)
    FileUtils.cp(zip([{"#{path}@v1.0.0/iyi.mod", "module #{path}\n", REGULAR}]), File.join(served, "v1.0.0.zip"))
    File.write(File.join(served, "v1.0.0.mod"), "module #{path}\n")
    env({"IYI_PROXY" => "file://#{WORK}/proxy"}) do
      refused_tree = refused?(/refused by check/) { Iyi::Mod::Fetcher.checkout(path, V1) { raise ModError.new("refused by check") } }
      text = refused?(/refused by check/) { Iyi::Mod::Fetcher.manifest(path, V1) { raise ModError.new("refused by check") } }
      target = Iyi::Mod::Fetcher.cache_target(path, V1)
      clean = !File.exists?(target) && Dir.children(File.dirname(target)).none?(&.starts_with?("fetch")) &&
              !File.exists?(Iyi::Mod::Fetcher.download_path(path, V1, "zip")) &&
              !File.exists?(Iyi::Mod::Fetcher.download_path(path, V1, "mod"))
      seen = [] of String
      dir = Iyi::Mod::Fetcher.checkout(path, V1) { |staging| seen << staging }
      accepted = dir == target && seen.size == 1 && seen[0] != target &&
                 File.exists?(Iyi::Mod::Fetcher.download_path(path, V1, "zip"))
      refused_tree && text && clean && accepted
    end
  },
  "legacy-restate-sumdb" => -> {
    dir = project
    source = tree
    File.write(File.join(dir, "iyi.sum"), "example.test/m v1.0.0 #{Iyi::Mod::Sum.legacy_tree_hash(source)}\n")
    env({"IYI_SUMDB" => "#{KEY} file://#{WORK}/no-sumdb"}) do
      checker = Iyi::Mod::Sum.checker(dir, IO::Memory.new)
      refused?(/SECURITY/) { checker.tree(sel("example.test/m"), source) }
    end
  },
  # Contract 1 with each object's cap and the deadlines.
  "fetch-arguments" => -> {
    env({"IYI_PROXY" => "https://good.invalid"}) do
      {"@v/v1.0.0.zip" => "524288000", "@v/v1.0.0.mod" => "16777216", "@v/list" => "1048576"}.all? do |suffix, cap|
        File.delete?(LOG)
        Iyi::Mod::Proxy.get("example.test/m", suffix)
        line = network.lines.first? || ""
        line.starts_with?("iyi-fetch --contract 1 --output ") &&
          line.includes?(" --max-bytes #{cap} --idle-timeout-ms 30000 --deadline-ms 1800000 ") &&
          line.ends_with?(" -- https://good.invalid/example.test/m/#{suffix}")
      end
    end
  },
  # The helper beside the compiler runs, never one found on PATH.
  "helper-beside-compiler" => -> {
    env({"IYI_PROXY" => "https://good.invalid"}) do
      Iyi::Mod::Proxy.get("example.test/m", "@v/list")
      network.starts_with?("iyi-fetch ") && !network.includes?("hijacked")
    end
  },
  # An exit outside the contract, or exit 1 with no status (a panic), is a
  # broken installation that even a pipe does not pass on.
  "helper-exit-is-installation" => -> {
    {"crash" => /failed \(exit 42\)/, "panic" => /exited 1 without an HTTP status/}.all? do |host, message|
      env({"IYI_PROXY" => "https://#{host}.invalid|https://good.invalid"}) do
        refused?(message) { Iyi::Mod::Proxy.get("example.test/m", "@v/list") } && !network.includes?("good.invalid")
      end
    end
  },
  # Exit 0 is trusted only with a body within the cap.
  "helper-whole-body" => -> {
    env({"IYI_PROXY" => "https://huge.invalid"}) do
      refused?(/without a whole body/) { Iyi::Mod::Proxy.get("example.test/m", "@v/list") }
    end
  },
  # The private directory goes after every exit, a stranded `.partial` and
  # all.
  "helper-cleanup" => -> {
    stranded = env({"IYI_PROXY" => "https://stranded.invalid"}) do
      refused?(/stranded/) { Iyi::Mod::Proxy.get("example.test/m", "@v/list") }
    end
    panic = env({"IYI_PROXY" => "https://panic.invalid"}) do
      refused?(/without an HTTP status/) { Iyi::Mod::Proxy.get("example.test/m", "@v/list") }
    end
    stranded && panic && Dir.children(ENV["IYI_CACHE_DIR"]).none?(&.starts_with?("iyi-fetch"))
  },
  "zip-limits" => -> {
    deep = (["d"] * 100).join('/') + "/x"
    many = (0..65535).map { |i| {"#{PREFIX}f#{i}", "", REGULAR} }
    extract_refused?([{"#{PREFIX}#{deep}", "1", REGULAR}], /too deep/) &&
    extract_refused?([{"#{PREFIX}con.txt", "1", REGULAR}], /Windows/) &&
    extract_refused?([{"#{PREFIX}LPT3", "1", REGULAR}], /Windows/) &&
    extract_refused?([{"#{PREFIX}name.", "1", REGULAR}], /Windows/) &&
    extract_refused?([{"#{PREFIX}name ", "1", REGULAR}], /Windows/) &&
    extract_refused?([{"#{PREFIX}GIT~1", "1", REGULAR}], /Windows/) &&
    !extract_refused?([{"#{PREFIX}console.txt", "1", REGULAR}, {"#{PREFIX}a~b", "1", REGULAR}], /./) &&
    extract_refused?(many, /too many files/)
  },
}

only = ARGV[1]?
failed = [] of String
CHECKS.each do |name, check|
  next if only && only != name
  begin
    if check.call
      STDOUT.puts "  held: #{name}"
    else
      failed << name
      STDERR.puts "  GUARD DID NOT HOLD: #{name}"
    end
  rescue ex
    STDERR.puts "  harness: #{name}: unexpected #{ex.class}: #{ex.message}"
    exit 2
  end
end
exit(failed.empty? ? 0 : 1)
