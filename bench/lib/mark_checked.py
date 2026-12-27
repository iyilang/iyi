#!/usr/bin/env python3
"""mark_checked.py PRELUDE NAME OUT: src/iyi/prelude.iyi with the collector's tables checked as it runs, for bench/concurrent_mark.sh.

NAME is `intact`, or a row of BREAKS: the same copy with one condition broken. What the marker works out quickly is compared with the
slow way: an arena's live count with its black chunks, a layout's place with the search for it, a chunk handed out with zeroes. The first
difference ends the program with status 1 and a sentence that starts with `CHECK:`. Two places for live counts instead of sixty-four, and
a collection every three megabytes, so a short program gets to every condition. Exits 3 when a line it changes is not there once."""
import sys

CHECKS = [
    # Read where the scavenge asks for it, when every marker has handed its counts over.
    ("          empty = IyiHeap.arena_live(arena) == 0\n", """          black = 0_u64
          at = 0_u64
          marks = IyiHeap.read64(arena + IyiHeap::OFF_MARKS)
          high = IyiHeap.read64(arena + IyiHeap::OFF_HIGH)
          chunks = high > IyiHeap.arena_first(arena) ? IyiHeap.chunk_index(arena, high &- 1_u64) &+ 1_u64 : 0_u64
          while at < chunks
            black = black &+ 1_u64 if IyiHeap.read8(marks &+ at) == BLACK && IyiHeap.read8(arena &+ IyiHeap::META &+ at &* IyiHeap::META_ENTRY) & IyiHeap::FREE_FLAG == 0
            at = at &+ 1_u64
          end
          IyiRoots.fatal("CHECK: an arena counts fewer live chunks than are marked in it\\n") if IyiHeap.arena_live(arena) < black
          empty = IyiHeap.arena_live(arena) == 0
"""),
    ("            entry = layout_entry(type_id)\n", """            entry = layout_entry(type_id)
            IyiRoots.fatal("CHECK: the index and the search give two layouts for one type\\n") if entry != layout_search(type_id)
"""),
    ("        index = __iyi_mmap(8_u64 &+ (last &+ 1_u64) &* 4_u64).address\n", """        IyiRoots.fatal("CHECK: the index of the layouts is larger than 64 MB\\n") if last > 16777216_u64
        index = __iyi_mmap(8_u64 &+ (last &+ 1_u64) &* 4_u64).address
"""),
    ("""                word = word &+ 16_u64
              end
            end
""", """                word = word &+ 16_u64
              end
              word = head
              while word < stop
                IyiRoots.fatal("CHECK: a chunk off a list is handed out with old words in it\\n") if read64(word) != 0_u64
                word = word &+ 8_u64
              end
            end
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
    ("LIVE_SLOTS = 64_u64", "LIVE_SLOTS = 2_u64"),
    ("      def self.next_budget(survived : UInt64) : UInt64\n", """      def self.next_budget(survived : UInt64) : UInt64
        return 3000000_u64 if survived != 1_u64
"""),
]

BREAKS = {
    "far-ids-indexed": ("&* ENTRY) >= 0x40000000_u64\n", "&* ENTRY) >= 0x8000000000000000_u64\n"),
    "far-ids-dropped": ("return layout_search(type_id) if type_id > IyiHeap.read64(index)", "return 0_u64 if type_id > IyiHeap.read64(index)"),
    "count-to-the-first": ("        if IyiHeap.read64(place) != arena\n", "        if IyiHeap.read64(place) == 0_u64\n"),
    "count-overwritten": ("          add_live(place)\n          IyiHeap.write64(place, arena)\n", "          IyiHeap.write64(place, arena)\n"),
    "count-unmarked": ("          IyiHeap.write64(w &+ W_LIVE_USED, IyiHeap.read64(w &+ W_LIVE_USED) | 1_u64.unsafe_shl(slot))\n", ""),
    "count-left-behind": ("        while used != 0\n          add_live(place) if used & 1_u64 != 0\n", "        while used > 1_u64\n          add_live(place) if used & 1_u64 != 0\n"),
    "index-one-off": ("&* 4_u64).value = place.to_i32\n", "&* 4_u64).value = (place &+ ENTRY).to_i32\n"),
    "fourth-word-kept": ("          write64(block &+ 24_u64, 0_u64)\n", ""),
    "last-link-kept": ("          write64(stop &- chunk &+ OFF_LINK, 0_u64)\n", ""),
    "carved-place-off": ("            slot = slot &+ 1_u64\n            following = listed", "            following = listed"),
    "odd-word-kept": ("              if index & 1 != 0\n                write64(word, 0_u64)\n", "              if index & 1 != 0\n"),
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
