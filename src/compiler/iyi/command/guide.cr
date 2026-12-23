# iyi: `iyi guide` - the language guide, offline, page by page.
#
# The pages are src/compiler/command/guide/*.md, read into the binary at build time,
# so the guide is in every download with no source tree and no network. The
# self-hosted driver (command/driver.iyi) embeds the same files and prints the
# same bytes; bench/guide.py compiles and runs every example in them.
require "levenshtein"

class Iyi::Command
  GUIDE_PAGES = {
    {"start", "install, hello, a new project", {{ read_file("#{__DIR__}/../../command/guide/start.md") }}},
    {"syntax", "values, strings, collections, methods, control flow", {{ read_file("#{__DIR__}/../../command/guide/syntax.md") }}},
    {"types", "classes, structs, unions, traits, generics", {{ read_file("#{__DIR__}/../../command/guide/types.md") }}},
    {"errors", "errors as values, `!`, panics, `defer`", {{ read_file("#{__DIR__}/../../command/guide/errors.md") }}},
    {"modules", "`import`, `pub`, where an `impl` may live, iyi.mod", {{ read_file("#{__DIR__}/../../command/guide/modules.md") }}},
    {"tests", "`iyi test`, named cases, assertions", {{ read_file("#{__DIR__}/../../command/guide/tests.md") }}},
    {"concurrency", "groups, tasks, channels, sharing", {{ read_file("#{__DIR__}/../../command/guide/concurrency.md") }}},
    {"unsafe", "raw memory and C bindings", {{ read_file("#{__DIR__}/../../command/guide/unsafe.md") }}},
    {"std", "the standard library, module by module", {{ read_file("#{__DIR__}/../../command/guide/std.md") }}},
    {"from-ruby-crystal", "what differs if you know either", {{ read_file("#{__DIR__}/../../command/guide/from-ruby-crystal.md") }}},
    {"tools", "check, fix, doc and the other verbs", {{ read_file("#{__DIR__}/../../command/guide/tools.md") }}},
    {"skill", "a skill file for coding agents", {{ read_file("#{__DIR__}/../../command/guide/skill.md") }}},
  }

  private def guide
    if options.any? { |option| option == "--help" || option == "-h" }
      print guide_usage
      return
    end
    if extra = options[1]?
      abort! "guide takes one topic, and '#{extra}' is a second", :USAGE_ERROR
    end
    unless topic = options.first?
      print guide_usage
      return
    end
    if page = GUIDE_PAGES.find { |name, _, _| name == topic }
      print page[2]
      return
    end
    similar = Levenshtein.find(topic, GUIDE_PAGES.map { |name, _, _| name }.to_a)
    hint = similar ? "; did you mean `#{similar}`?" : "."
    abort! "there is no guide page `#{topic}`#{hint} `#{Command.program_name} guide` lists them", :USAGE_ERROR
  end

  private def guide_usage : String
    String.build do |io|
      io << "Usage: " << Command.program_name << " guide [TOPIC]\n\n"
      io << "Print the language guide, a page at a time, with no network and no source\n"
      io << "tree. With no TOPIC, list the topics.\n\n"
      io << "Topics:\n"
      GUIDE_PAGES.each { |name, about, _| io << "  " << name.ljust(20) << about << '\n' }
    end
  end
end
