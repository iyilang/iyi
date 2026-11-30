require "../spec_helper"
require "../../src/compiler/iyi/mod/sum"
require "../../src/compiler/iyi/mod/zip"

describe Iyi::Mod::Zip do
  it "preserves the direct tree hash, including CRLF and symlink checkout bytes" do
    with_tempdir do
      Dir.mkdir_p("source/sub")
      File.write("source/iyi.mod", "module example.test/team/lib\n")
      File.write("source/sub/plain.iyi", "one\ntwo\n")
      File.write("source/sub/crlf.iyi", "one\r\ntwo\r\n")
      File.write("source/link", "sub/plain.iyi")
      Iyi::Mod::Zip.write("source", "example.test/team/lib", "v1.2.3", "module.zip")
      Iyi::Mod::Zip.extract("module.zip", "example.test/team/lib", "v1.2.3", "extracted")
      Iyi::Mod::Sum.tree_hash("extracted").should eq Iyi::Mod::Sum.tree_hash("source")
    end
  end

  it "refuses traversal and case-folding collisions" do
    with_tempdir do
      Dir.mkdir_p("source/aa")
      Dir.mkdir_p("source/bb")
      File.write("source/aa/x", "one")
      File.write("source/bb/x", "two")
      Iyi::Mod::Zip.write("source", "example.test/team/lib", "v1.2.3", "good.zip")
      original = File.read("good.zip")
      File.write("traversal.zip", original.gsub("/aa/", "/../"))
      expect_raises(Iyi::Mod::ModError, /unsafe path/) do
        Iyi::Mod::Zip.extract("traversal.zip", "example.test/team/lib", "v1.2.3", "traversal")
      end
      File.write("collision.zip", original.gsub("/bb/", "/AA/"))
      expect_raises(Iyi::Mod::ModError, /case-colliding/) do
        Iyi::Mod::Zip.extract("collision.zip", "example.test/team/lib", "v1.2.3", "collision")
      end
    end
  end
end
