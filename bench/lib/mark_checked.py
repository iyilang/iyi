#!/usr/bin/env python3
"""mark_checked.py PRELUDE NAME OUT: src/iyi/prelude.iyi with the collector's tables checked as it runs, for bench/concurrent_mark.sh.

NAME is `intact`, or a row of BREAKS: the same copy with one condition broken. What the runtime works out quickly is compared with the
slow way: a layout's place in the index with the search for it, a chunk handed out with zeroes, a carved list with its page's worth. The
first difference ends the program with status 1 and a sentence that starts with `CHECK:`. A collection every three megabytes, so a short
program gets to every condition. Exits 3 when a line it changes is not there once."""
import sys

CHECKS = [
    ("            entry = layout_entry(type_id)\n", """            entry = layout_entry(type_id)
            IyiRoots.fatal("CHECK: the index and the search give two layouts for one type\\n") if entry != layout_search(type_id)
"""),
    ("        index = __iyi_mmap(8_u64 &+ (last &+ 1_u64) &* 4_u64).address\n", """        IyiRoots.fatal("CHECK: the index of the layouts is larger than 64 MB\\n") if last > 16777216_u64
        index = __iyi_mmap(8_u64 &+ (last &+ 1_u64) &* 4_u64).address
"""),
    ("""          bytes = bytes + 1_i64
          filled = filled &+ 1_u64
        end
""", """          bytes = bytes + 1_i64
          filled = filled &+ 1_u64
        end
        filled = 0_u64
        while filled < count
          IyiRoots.fatal("CHECK: a cleared block has old bytes in it\\n") if read8(start &+ filled) != 0_u64
          filled = filled &+ 1_u64
        end
"""),
    # The list ends inside the page's worth, and has every chunk of it but the one handed out.
    ("          write64(stop &- chunk &+ OFF_LINK, 0_u64)\n", """          write64(stop &- chunk &+ OFF_LINK, 0_u64)
          listed = table[index]
          many = 0_u64
          while listed != 0_u64
            IyiRoots.fatal("CHECK: a carved list leaves its page's worth\\n") if listed >= stop || listed <= cursor
            IyiRoots.fatal("CHECK: a carved chunk has another's place\\n") if read64(listed &+ OFF_INDEX) != chunk_index(arena, listed)
            many = many &+ 1_u64
            listed = read64(listed &+ OFF_LINK)
          end
          IyiRoots.fatal("CHECK: a carved list is short\\n") if many != count &- 1_u64
"""),
    ("      def self.next_budget(survived : UInt64) : UInt64\n", """      def self.next_budget(survived : UInt64) : UInt64
        return 3000000_u64 if survived != 1_u64
"""),
]

BREAKS = {
    "index-one-off": ("&* 4_u64).value = place.to_i32\n", "&* 4_u64).value = (place &+ ENTRY).to_i32\n"),
    "far-ids-indexed": ("&* ENTRY) >= 0x40000000_u64\n", "&* ENTRY) >= 0x8000000000000000_u64\n"),
    "far-ids-dropped": ("return layout_search(type_id) if type_id > IyiHeap.read64(index)", "return 0_u64 if type_id > IyiHeap.read64(index)"),
    "fourth-word-kept": ("          write64(block &+ 24_u64, 0_u64)\n", ""),
    "last-link-kept": ("          write64(stop &- chunk &+ OFF_LINK, 0_u64)\n", ""),
    "carved-place-off": ("            slot = slot &+ 1_u64\n            following = listed", "            following = listed"),
}


def main():
    source, name, out = sys.argv[1:]
    text = open(source, encoding="utf-8").read()
    for old, new in CHECKS + ([] if name == "intact" else [BREAKS[name]]):
        if text.count(old) != 1:
            print(f"mark_checked: {name}: the line is there {text.count(old)} times: {old.strip()[:90]}", file=sys.stderr)
            return 3
        text = text.replace(old, new)
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    return 0


sys.exit(main())
