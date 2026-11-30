require "../spec_helper"
require "../../src/compiler/iyi/mod/proxy"
require "../../src/compiler/iyi/mod/sumdb/transport"
require "../../src/compiler/iyi/mod/fetcher"

describe Iyi::Mod::Proxy do
  it "escapes uppercase characters without changing the module identity" do
    Iyi::Mod::Proxy.escape("github.com/Tuntii/Kilim/v2").should eq("github.com/!tuntii/!kilim/v2")
    # The escape is one-to-one because no module path may contain `!`.
    expect_raises(Iyi::Mod::ModError, /not a module path/) { Iyi::Mod::ModFile.parse("module github.com/!tuntii\n", "spec") }
    upper = Iyi::Mod::Fetcher.cache_target("example.test/Team", SemanticVersion.parse("1.0.0"))
    lower = Iyi::Mod::Fetcher.cache_target("example.test/team", SemanticVersion.parse("1.0.0"))
    upper.downcase.should_not eq(lower.downcase)
  end

  it "matches private module patterns against whole path prefixes" do
    Iyi::Mod::Proxy.matches?("git.example.org/team/package", "*.example.org/team").should be_true
    Iyi::Mod::Proxy.matches?("git.example.org/teams/package", "*.example.org/team").should be_false
    Iyi::Mod::Proxy.matches?("git.example.org/team/package", "*.example.org/*").should be_true
    # Go drops one trailing slash from each pattern.
    Iyi::Mod::Proxy.matches?("corp.example/x", "corp.example/").should be_true
    Iyi::Mod::Proxy.matches?("corp.example", "corp.example/").should be_true
  end

  it "bypasses both the proxy and checksum database for IYI_PRIVATE" do
    names = ["IYI_PRIVATE", "IYI_NOPROXY", "IYI_NOSUMDB", "IYI_PROXY", "IYI_SUMDB"]
    old = names.to_h { |name| {name, ENV[name]?} }
    begin
      ENV["IYI_PRIVATE"] = "example.test/team"
      # Empty is unset, as in Go: IYI_PRIVATE still applies.
      ENV["IYI_NOPROXY"] = ""
      ENV["IYI_NOSUMDB"] = ""
      ENV["IYI_PROXY"] = "off"
      ENV["IYI_SUMDB"] = "invalid key with too many parts"
      path = "example.test/team/project"
      Iyi::Mod::Proxy.get(path, "@v/list").should be_nil
      Iyi::Mod::SumDB::Transport.verify(path, "v1.0.0", "h2:#{"0" * 64}", false)
    ensure
      old.each do |name, value|
        if value
          ENV[name] = value
        else
          ENV.delete(name)
        end
      end
    end
  end

  it "refuses an exact version response naming a different version" do
    names = ["IYI_PROXY", "IYI_PRIVATE", "IYI_NOPROXY"]
    old = names.to_h { |name| {name, ENV[name]?} }
    begin
      ENV.delete("IYI_PRIVATE")
      ENV.delete("IYI_NOPROXY")
      with_tempdir do
        Dir.mkdir_p("proxy/example.test/team/@v")
        info = "proxy/example.test/team/@v/v1.2.3.info"
        ENV["IYI_PROXY"] = "file:///" + "#{Dir.current}/proxy".gsub('\\', '/').lchop('/')
        File.write(info, %({"Version":"v1.2.3","Time":"2020-01-01T00:00:00Z"}))
        Iyi::Mod::Fetcher.has_version?("example.test/team", SemanticVersion.parse("1.2.3")).should be_true
        File.write(info, %({"Version":"v1.2.4","Time":"2020-01-01T00:00:00Z"}))
        Iyi::Mod::Fetcher.has_version?("example.test/team", SemanticVersion.parse("1.2.3")).should be_false
      end
    ensure
      old.each do |name, value|
        if value
          ENV[name] = value
        else
          ENV.delete(name)
        end
      end
    end
  end

  {% unless flag?(:win32) %}
    it "falls through on missing responses and only uses a pipe for a server error" do
      names = ["IYI_PROXY", "IYI_PRIVATE", "IYI_NOPROXY"]
      old = names.to_h { |name| {name, ENV[name]?} }
      begin
        ENV.delete("IYI_PRIVATE")
        ENV.delete("IYI_NOPROXY")
        with_tempdir do
          root = Dir.current
          Dir.mkdir_p("good/example.test/team/@v")
          File.write("good/example.test/team/@v/list", "v1.0.0\n")
          File.write("helper", "#!/bin/sh\ncase \"$*\" in *gone.invalid*) printf '410\\n'; exit 1;; *failure.invalid*) printf '500\\n'; exit 1;; *refused.invalid*) exit 2;; *capped.invalid*) exit 3;; *unexpected.invalid*) exit 42;; *panicked.invalid*) exit 1;; esac\nexit 2\n")
          File.chmod("helper", 0o755)
          Iyi::Mod::Proxy.helper_path = "#{root}/helper"
          good = "file:///" + "#{root}/good".gsub('\\', '/').lchop('/')
          path = "example.test/team"
          ENV["IYI_PROXY"] = "file:///" + "#{root}/missing".gsub('\\', '/').lchop('/') + ",#{good}"
          String.new(Iyi::Mod::Proxy.get(path, "@v/list").not_nil!).should eq "v1.0.0\n"
          ENV["IYI_PROXY"] = "https://gone.invalid,#{good}"
          String.new(Iyi::Mod::Proxy.get(path, "@v/list").not_nil!).should eq "v1.0.0\n"
          ENV["IYI_PROXY"] = "https://failure.invalid,#{good}"
          expect_raises(Iyi::Mod::ModError, /status 500/) { Iyi::Mod::Proxy.get(path, "@v/list") }
          ENV["IYI_PROXY"] = "https://failure.invalid|#{good}"
          String.new(Iyi::Mod::Proxy.get(path, "@v/list").not_nil!).should eq "v1.0.0\n"
          # A failed fetch (2) and the cap (3) are the fetch's: a pipe passes
          # them on, a comma does not.
          {"refused", "capped"}.each do |host|
            ENV["IYI_PROXY"] = "https://#{host}.invalid,#{good}"
            expect_raises(Iyi::Mod::ModError, /IYI_PROXY: https:\/\/#{host}/) { Iyi::Mod::Proxy.get(path, "@v/list") }
            ENV["IYI_PROXY"] = "https://#{host}.invalid|#{good}"
            String.new(Iyi::Mod::Proxy.get(path, "@v/list").not_nil!).should eq "v1.0.0\n"
          end
          # Any other exit, or exit 1 with no status (a panic), is a broken
          # installation, which no separator passes on.
          {",", "|"}.each do |separator|
            ENV["IYI_PROXY"] = "https://unexpected.invalid#{separator}#{good}"
            expect_raises(Iyi::Mod::ModError, /failed \(exit 42\).*reinstall iyi/) { Iyi::Mod::Proxy.get(path, "@v/list") }
            ENV["IYI_PROXY"] = "https://panicked.invalid#{separator}#{good}"
            expect_raises(Iyi::Mod::ModError, /exited 1 without an HTTP status/) { Iyi::Mod::Proxy.get(path, "@v/list") }
          end
        end
      ensure
        Iyi::Mod::Proxy.helper_path = nil
        old.each do |name, value|
          if value
            ENV[name] = value
          else
            ENV.delete(name)
          end
        end
      end
    end

    it "does not fall through for missing or incompatible helpers" do
      old = ENV["IYI_PROXY"]?
      begin
        ENV["IYI_PROXY"] = "https://127.0.0.1:9|direct"
        with_tempdir do
          Iyi::Mod::Proxy.helper_path = "#{Dir.current}/missing-helper"
          expect_raises(Iyi::Mod::ModError, /iyi-fetch.*IYI_PROXY=direct/) { Iyi::Mod::Proxy.get("example.test/m", "@v/list") }
          File.write("helper", "#!/bin/sh\nexit 64\n")
          File.chmod("helper", 0o755)
          Iyi::Mod::Proxy.helper_path = "#{Dir.current}/helper"
          expect_raises(Iyi::Mod::ModError, /exit 64.*reinstall iyi/) { Iyi::Mod::Proxy.get("example.test/m", "@v/list") }
        end
      ensure
        Iyi::Mod::Proxy.helper_path = nil
        if old
          ENV["IYI_PROXY"] = old
        else
          ENV.delete("IYI_PROXY")
        end
      end
    end

    it "passes contract 1 with each object's cap and the deadlines" do
      names = ["IYI_PROXY", "IYI_PRIVATE", "IYI_NOPROXY"]
      old = names.to_h { |name| {name, ENV[name]?} }
      begin
        ENV.delete("IYI_PRIVATE")
        ENV.delete("IYI_NOPROXY")
        ENV["IYI_PROXY"] = "https://proxy.example"
        with_tempdir do
          root = Dir.current
          File.write("helper", "#!/bin/sh\nprintf '%s\\n' \"$@\" > '#{root}/args'\nwhile [ \"$1\" != --output ]; do shift; done\nprintf body > \"$2\"\necho 200\n")
          File.chmod("helper", 0o755)
          Iyi::Mod::Proxy.helper_path = "#{root}/helper"
          {"@v/v1.0.0.zip" => "524288000", "@v/v1.0.0.mod" => "16777216", "@v/list" => "1048576"}.each do |suffix, cap|
            String.new(Iyi::Mod::Proxy.get("example.test/m", suffix).not_nil!).should eq "body"
            args = File.read_lines("args")
            args[0, 3].should eq ["--contract", "1", "--output"]
            args[4, 6].should eq ["--max-bytes", cap, "--idle-timeout-ms", "30000", "--deadline-ms", "1800000"]
            args[-2, 2].should eq ["--", "https://proxy.example/example.test/m/#{suffix}"]
            File.basename(args[3]).should eq "download"
            Dir.exists?(File.dirname(args[3])).should be_false
          end
        end
      ensure
        Iyi::Mod::Proxy.helper_path = nil
        old.each do |name, value|
          if value
            ENV[name] = value
          else
            ENV.delete(name)
          end
        end
      end
    end

    it "only reads a whole body and removes its private directory after every exit" do
      begin
        with_tempdir do
          root = Dir.current
          File.write("helper", <<-SH)
            #!/bin/sh
            while [ "$1" != --output ]; do shift; done
            out="$2"
            echo "$out" > '#{root}/marker'
            [ ! -e "$out" ] && [ ! -e "$out.partial" ] || exit 70
            case "$(cat '#{root}/mode')" in
              big) printf 0123456789A > "$out"; echo 200;;
              none) echo 200;;
              stranded) printf part > "$out.partial"; exit 2;;
              panic) printf part > "$out.partial"; exit 1;;
              killed) printf part > "$out.partial"; kill -9 $$;;
              taken) printf part > "$out.partial"; exit 64;;
            esac
            SH
          File.chmod("helper", 0o755)
          Iyi::Mod::Proxy.helper_path = "#{root}/helper"
          {
            "big"      => /exited 0 without a whole body of at most 10 bytes/,
            "none"     => /exited 0 without a whole body/,
            "stranded" => /example\.test\/x/,
            "panic"    => /exited 1 without an HTTP status/,
            "killed"   => /killed by a signal/,
            "taken"    => /exit 64/,
          }.each do |mode, message|
            File.write("mode", mode)
            error = expect_raises(Exception, message) { Iyi::Mod::Proxy.fetch("https://example.test/x", 10_i64) }
            # Only a failed fetch is the proxy's; the rest name the helper.
            error.is_a?(Iyi::Mod::Proxy::Failure).should eq(mode == "stranded")
            output = File.read("marker").strip
            Dir.exists?(File.dirname(output)).should be_false
          end
        end
      ensure
        Iyi::Mod::Proxy.helper_path = nil
      end
    end
  {% end %}

  it "distinguishes missing files from oversize files" do
    with_tempdir do
      base = "file:///" + Dir.current.gsub('\\', '/').lchop('/')
      missing = expect_raises(Iyi::Mod::Proxy::Failure) { Iyi::Mod::Proxy.fetch("#{base}/missing", 2_i64) }
      missing.missing?.should be_true
      File.write("large", "abc")
      large = expect_raises(Iyi::Mod::Proxy::Failure) { Iyi::Mod::Proxy.fetch("#{base}/large", 2_i64) }
      large.missing?.should be_false
    end
  end

  it "keeps comma and pipe fallback policy on their preceding sources" do
    old = ENV["IYI_PROXY"]?
    begin
      ENV["IYI_PROXY"] = "https://one.example,https://two.example|direct"
      entries = Iyi::Mod::Proxy.sources
      entries.map(&.location).should eq(["https://one.example", "https://two.example", "direct"])
      entries.map(&.fallback_any).should eq([false, true, false])
      ENV["IYI_PROXY"] = "https://one.example,,direct"
      expect_raises(Iyi::Mod::ModError, /empty entry/) { Iyi::Mod::Proxy.sources }
    ensure
      if old
        ENV["IYI_PROXY"] = old
      else
        ENV.delete("IYI_PROXY")
      end
    end
  end
end
