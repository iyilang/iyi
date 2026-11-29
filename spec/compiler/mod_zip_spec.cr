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
end
