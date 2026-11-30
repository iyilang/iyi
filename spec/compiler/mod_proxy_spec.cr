require "../spec_helper"
require "../../src/compiler/iyi/mod/proxy"

describe Iyi::Mod::Proxy do
  it "escapes uppercase characters without changing the module identity" do
    Iyi::Mod::Proxy.escape("github.com/Tuntii/Kilim/v2").should eq("github.com/!tuntii/!kilim/v2")
  end

  it "matches private module patterns against whole path prefixes" do
    Iyi::Mod::Proxy.matches?("git.example.org/team/package", "*.example.org/team").should be_true
    Iyi::Mod::Proxy.matches?("git.example.org/teams/package", "*.example.org/team").should be_false
    Iyi::Mod::Proxy.matches?("git.example.org/team/package", "*.example.org/*").should be_true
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
