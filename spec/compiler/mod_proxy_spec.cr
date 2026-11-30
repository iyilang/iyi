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
        ENV["IYI_PROXY"] = "file://#{Dir.current}/proxy"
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

  it "falls through on missing responses and only uses a pipe for a server error" do
    names = ["IYI_PROXY", "IYI_PRIVATE", "IYI_NOPROXY", "PATH"]
    old = names.to_h { |name| {name, ENV[name]?} }
    begin
      ENV.delete("IYI_PRIVATE")
      ENV.delete("IYI_NOPROXY")
      with_tempdir do
        root = Dir.current
        Dir.mkdir_p("good/example.test/team/@v")
        File.write("good/example.test/team/@v/list", "v1.0.0\n")
        Dir.mkdir("shim")
        File.write("shim/curl", "#!/bin/sh\ncase \"$*\" in *gone.invalid*) printf 410; exit 22;; *failure.invalid*) printf 500; exit 22;; esac\nexec /usr/bin/curl \"$@\"\n")
        File.chmod("shim/curl", 0o755)
        ENV["PATH"] = "#{root}/shim:#{old["PATH"]}"
        good = "file://#{root}/good"
        path = "example.test/team"
        ENV["IYI_PROXY"] = "file://#{root}/missing,#{good}"
        String.new(Iyi::Mod::Proxy.get(path, "@v/list").not_nil!).should eq "v1.0.0\n"
        ENV["IYI_PROXY"] = "https://gone.invalid,#{good}"
        String.new(Iyi::Mod::Proxy.get(path, "@v/list").not_nil!).should eq "v1.0.0\n"
        ENV["IYI_PROXY"] = "https://failure.invalid,#{good}"
        expect_raises(Iyi::Mod::ModError, /status 500/) { Iyi::Mod::Proxy.get(path, "@v/list") }
        ENV["IYI_PROXY"] = "https://failure.invalid|#{good}"
        String.new(Iyi::Mod::Proxy.get(path, "@v/list").not_nil!).should eq "v1.0.0\n"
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
