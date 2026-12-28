#!/usr/bin/env python3
"""native_rule_audit.py: whether the random checks see each rule of the optimizer and the native back end broken.

    native_rule_audit.py list
    native_rule_audit.py run WORK IYI LLC [--rules REGEX] [--part K/N] [--jobs N]

A rule is a line of src/compiler/ir/opt or src/compiler/native that ends in its name, `# words-one-word`. Its mutant is the one its
gate holds (bench/native_*_exercise.sh) or, for a rule a gate has only good cases of, the one of MUTANTS below. `run` builds the
sound tools, then a tool for each mutant, and gives it to native_opt_flow.py, native_code_flow.py's four kinds and the allocation
walk, until one of them sees it. WORK/audit.tsv has a row for each rule: its name, its file and the check, or NOT SEEN; a rule that
is in it is not run again. ALIKE names the rules whose mutant no check can see, and why.

LLVM's llc answers for the machine code, so `run` needs Linux x86_64. A rule takes from three seconds to three minutes.
"""
import collections
import glob
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys

REPO = Path(__file__).resolve().parent.parent
PLACES = ("src/compiler/ir/opt", "src/compiler/native")
# The rules in src/compiler/ir/opt that only the code generators ask: their mutant is a code generator.
ASKED_BY_BACK_END = {"wide-high-zero"}
NAME = re.compile(r"# ([a-z0-9]+(?:-[a-z0-9]+)+)\s*$")
DEFAULT_TIER = "cfg-simplify,mem2reg,simplify,dce,cfg-simplify"
# The checks in the order they are tried: the cheap ones and those that see most come first.
GRAPHS = ("release", "thread", "ifconv", "cfg-simplify,simplify,cse,licm,prove")
FUNCTIONS = [("loop", 40001, 40401, "release"), ("rule", 40001, 40201, "release"), ("loop", 40401, 43001, "release"), ("rule", 40201, 41201, "release"), ("rule", 41201, 44201, "release"),
             ("heap", 140001, 140801, "release"), ("code", 140001, 140801, "release")]
BACK_END = [("rule", 40001, 40201, "release"), ("rule", 40001, 40201, DEFAULT_TIER), ("rule", 40201, 41201, DEFAULT_TIER), ("rule", 40201, 41201, "")] + FUNCTIONS

# In the rule's line, or in the whole file when it is there once: what is replaced and by what.
MUTANTS = {
    "choose-opposite": ("== -1_i64", "!= 0_i64"),
    "choose-same-mask": ("clear.args[1 - c]}", "clear.args[c]}"),
    "most-same-three": ("return nil unless (pair[0] == a && pair[1] == c) || (pair[0] == c && pair[1] == a)", "nil"),
    "rejoin-written-here": ("break if writes_memory?(inst) || opaque?(inst)", "nil"),
    "rejoin-place-known": ("known = false unless", "known = true unless"),
    "rejoin-one-way": ("return nil if missing >= 0", "nil"),
    "rejoin-written-since": ("return nil if writes_memory?(inst) || opaque?(inst)", "nil"),
    "bytes-shifted": ("by.as(Int64) % 8 != 0_i64 || ", ""),
    "bytes-masked": ("return nil unless part == 0_i64 || part == 255_i64", "nil"),
    "bytes-apart": ("return nil unless one[k].from.nil? || other[k].from.nil?", "nil"),
    "bytes-one-word": (" && k + one.place == around", ""),
    "bytes-all-there": ("return nil if there != !one.from.nil?", "nil"),
    "bytes-low": ("number(wide, off)", "number(wide, off - 8)"),
    "bytes-high": ("if off < 0", "if off < -99"),
    "bytes-in-a-row": (" && here.offset == first.as(Spot).offset + step * k.to_i64", ""),
    "bytes-unwritten": ("return nil if writes_memory?(inst) || opaque?(inst)", "nil"),
    "bytes-index-wraps": ("(!narrow || (root.as(Inst).aux_int & 2_i64) != 0_i64)", "true"),
    "swap-extended": ("[canon_result(i, turned, i.type)]", "[turned]"),
    "sink-known-way": ("!@put_between.has_key?(from) && ", ""),
    "copy-loaded-first": ("ahead + behind", "[ahead, behind].map { |row| row.select { |inst| inst.op == Op::Gep } }.flatten + ahead.reject { |inst| inst.op == Op::Gep }.zip(behind).flat_map { |pair| [pair[0], pair[1]] }"),
    "copy-source": ("[from, build.const_int(types.int64, off)]", "[from, build.const_int(types.int64, off - 8_i64)]"),
    "copy-no-holes": ("next unless held == size", "nil"),
    "copy-each-field": (" || taken[k]", ""),
    "copy-one-place": ("return nil if from.nil? || !(place.nil? || place == from)", "return nil if from.nil?"),
    "copy-all-fields": ("return nil unless loads.size == count", "nil"),
    "copy-unwritten": ("return nil if writes_memory?(inst) || opaque?(inst)", "nil"),
    "copy-same-field": (" && int_value(gep.args[2]) == k.to_i64", ""),
    "late-written": (" && !writes_memory?(insts[at]) && !opaque?(insts[at])", ""),
    "ask-what-is-left": ("-1_i64 - by", "0_i64 - by"),
    "wide-add-carry-alone": ("[lo, hi]", "[lo, a[1]]"),
    "wide-high-zero": ("source.op == Op::ZExt", "(source.op == Op::ZExt || source.op == Op::SExt)"),
    "wide-by-word": ("a[0], by - 64)] if", "a[0], by - 63)] if"),
    "wide-shift-word": ("by - 64_i64)] if", "by - 63_i64)] if"),
    "half-from-memory": ("!@whole_reads.has_key?(i) && ", ""),
    "multiply-by-one": ("[fits ? a : canon_result(i, a, t)]", "[a]"),
    "low-half-cut": ("(user.aux_int & 2_i64) == 0_i64 && !not_negative?(user)", "true"),
    "low-half-zeros": (" && !not_negative?(arg)", ""),
    "low-half-extends": ("(i.aux_int & 2_i64) == 0_i64 && !not_negative?(i)", "true"),
    "low-half-passed": ("@whole_reads.count(arg)", "nil"),
    "index-shared": ("return unless single_local_use?(index, block) || (@uses[index]? || 0) == (@index_reads[index]? || 0)", "nil"),
    "int-inner-disp": ("disp = by.as(Int64)", "disp = by.as(Int64) + 1_i64"),
    "checked-offset": ("form.sub ? 0_i64 - by.as(Int64) : by.as(Int64)", "by.as(Int64)"),
    "address-only": ("(@uses[v]? || 0) == (@pointer_reads[v]? || 0)", "true"),
    "far-offset": ("by.as(Int64)}", "by.as(Int64) + 1_i64}"),
    "checked-sum-unread": ("return false unless (@address_reads[user]? || 0) == (@uses[user]? || 0)", "nil"),
    "checked-flag-alone": (": 0_i64 - immediate", ": 1_i64 - immediate"),
    "half-unread": ("reads[d.reg] == 0", "reads[d.reg] <= 1"),
    "half-one-block": ("reads[d.reg] = reads[d.reg] + 1 if home[d.reg] >= 0 && home[d.reg] != at", "nil"),
    "half-written-over": ("inst.uses.each { |use| reads[use.reg] = reads[use.reg] + 1 if use.kind == OperandKind::Virtual && defines?(inst, use.reg) }", "nil"),
    "half-flags-read": ("flags = true if reads_flags?(op, inst) || !inst.asm.nil?", "nil"),
    "repeated-one-way": ("from[s] = from[s] == -1 ? b : -2", "from[s] = b"),
    "repeated-kept-here": ("return false if (writes_of(insts[j]) & asked) != 0_u64", "nil"),
    "repeated-kept": ("return false if (writes_of(before[j]) & asked) != 0_u64", "nil"),
    "repeated-from-branch": ("j = at if inst.target == to", "nil"),
    "repeated-same": ("other.imm == test.imm && ", ""),
    "frame-factor": (" && (live_after[k + 1] & bit_of(r)) == 0_u64 && second.uses[0]", " && second.uses[0]"),
    "flags-read-in-memory": ("return true if (inst", "return false if (inst"),
    "address-of-narrow": ("[zext(src, src_type)]", "[src]"),
    "kept-range": ("return if @@fn == fn && @@base == Numbering.value_base", "return if @@fn == fn"),
    "tag-loop": (" || tag.targets.any? { |from| dominated?(from, block) }", ""),
    "fixed-params-attributes": ("next if value.is_a?(Global) && k < fn.param_attrs.size && !fn.param_attrs[k].empty?", "nil"),
    "lshr-bound": (".unsafe_shr(k.as(Int64).to_i32)", ".unsafe_shr(k.as(Int64).to_i32 + 1)"),
    "idiom-aligned": ("IntPredicate::EQ", "IntPredicate::NE"),
    "idiom-wide-run": ("IntPredicate::SGE", "IntPredicate::SLE"),
    "idiom-last-wide": ("32_i64", "33_i64"),
    "idiom-called": ("!wide_registers?", "true"),
    "word-run-routine": ('fn.name == "memcpy"', "true"),
    "wrap-meets": ("next unless other == join || (empty_arm?(other, head) && other.terminator.targets[0] == join)", "nil"),
    "wrap-one-phi": ("next if join.insts.size > 1 && join.insts[1].op == Op::Phi", "nil"),
    "wrap-no-flags": ("plain = new_inst(Op::Add, sum.type, [sum.args[0], sum.args[1]] of Value)", "plain = new_inst(Op::Add, sum.type, [sum.args[0], sum.args[1]] of Value, sum.aux_int)"),
    "choice-meets": ("return nil unless branch.targets.all? { |arm| arm == join || (empty_arm?(arm, head) && arm.terminator.targets[0] == join) }", "nil"),
    "choice-inverted": ("[] of Value, 1_i64)", "[] of Value, 0_i64)"),
    "choice-select": ("[cond, yes, no]", "[cond, no, yes]"),
    "choice-shift": ("shift.to_i64", "(shift - 1).to_i64"),
    "guard-one-way-out": ("leave.preds.size == 1 && ", ""),
    "guard-test-alone": ("return false unless speculatable?(inst) || (inst.op == Op::Load && !opaque?(inst))", "nil"),
    "float-loop-quiet": ("while loop_id >= 0 && !@calling[loop_id]", "while loop_id >= 0"),
    "kept-until-changed": ("KeptTables.forget if changed", "nil"),
    "divide-fits": ("return nil if most > 0_i64 && times.to_u64 > room // most.to_u64", "nil"),
    "prove-remainder": ("source.lo >= 0_i64 && source.lo <= source.hi ? 0_i64 : 1_i64 - by", "0_i64"),
    "compare-of-choice": ("return made.args[0] if holds.as(Bool)", "return made.args[0] unless holds.as(Bool)"),
    "deep-loops-saturate": ("factor < most_frequent", "factor < limit"),
    "neutral-overflow": ("if b == neutral", "if b == 0_i64"),
    "gep-zero": (" && zero_indices?(inst)", ""),
    "cast-back-width": ("whole = inst.op == Op::BitCast || (from.type.int? ? from.type.bits : inst.type.bits) == @mod.layout.pointer_size(0) * 8", "whole = true"),
    "simplify-left-uses": ("KeptTables.forget if @made", "nil"),
    "slot-phi-way": ("add_incoming(parts[m], from)", "add_incoming(parts[0], from)"),
    "narrow-align": ("while leaf.offset % known != 0_i64", "while false"),
    "thread-run-way-value": ("values[value]? || value", "value"),
    "thread-run-copied": (" || inst.op == Op::Alloca", ""),
    "thread-run-way-out": (" || run.includes?(other) || @dom.dominates?(place(other), place(before))", ""),
    "thread-run-readers": ("return false if side < 0", "side = 0 if side < 0"),
    "index-scale": ("inst.scale > 0 ? inst.scale : inst.size // 8", "inst.size // 8"),
    "memory-compare-zero": ("inst.size, m", "64, m"),
    "compare-width": ("alu(7, inst.size, ", "alu(7, 64, "),
    "half-sign-bits": ("65 - t.bits", "66 - t.bits"),
    "canon-call-result": ("settled ? taken[k] : canon(taken[k], locs[k].leaf_type)", "taken[k]"),
    "bit-test-register": (" && mask.uses[1].reg != copy.defs[0].reg", ""),
    "frame-rmw-dead": (" || (live_after[n] & bit_of(r)) != 0_u64", ""),
    "address-folded-liveness": ("after = nil.as(Array(UInt64)?)", "nil"),
    "carried-bit-operands": (" && sum.uses[0].reg != r", ""),
    "carry-read": (" || cond == 2 || cond == 3 || cond == 6 || cond == 7", ""),
    "copied-sum-other": (" && sum.uses[1].reg != d", ""),
    "jump-over-empty": ("t > b && next_block == t", "t > b"),
    "bounds-wide": ("@fixed == 0_i64 && @plus.size + @minus.size == 1", "true"),
    "bounds-wide-unknown": ("return false unless narrow?", "nil"),
    "bounds-counter-wraps": ("!fitting(counted.with(Sum.number(@step), 1_i64), phi.type.bits).nil?", "true"),
    "bounds-take-back": ("@sums.delete(value)", "nil"),
    "bounds-outside-sum": ("(inst.aux_int & 2_i64) != 0_i64 && ", ""),
    "bounds-zext": ("!need(made, -1_i64, -1_i64)", "false"),
    "bounds-other-counter": ("fitting(made, 32)", "made"),
    "bounds-fits": ("need(made, 1_i64, 0_i64 - most - 1_i64) && ", ""),
    "bounds-rising": ("(asked.way > 0_i64) == (@step > 0_i64)", "true"),
    "bounds-or-same": ("? -1_i64 :", "? -2_i64 :"),
    "bounds-not-below": ("need(x, -1_i64, -1_i64) && ", ""),
    "bounds-span": ("span.low >= 0_i64 && ", ""),
    "bounds-span-zext": ("if made && made.low >= 0_i64", "if made"),
    "bounds-span-trunc": ("made && any && made.within?(any) ? made : any", "made ? made : any"),
    "bounds-span-and": ("if side && side.low >= 0_i64", "if side"),
    "bounds-span-shift": ("if made && made.low >= 0_i64", "if made"),
    "bounds-span-remainder": ("made && made.low >= 0_i64 ? 0_i64 : 1_i64 - by", "0_i64"),
    "bounds-gathers-itself": (" || turn.phi != phi", ""),
    "bounds-gathers-start": ("4611686018427387904_i64", "9223372036854775807_i64"),
    "bounds-gathers-room": ("-2147483648_i64 : -2147483649_i64", "-2147483700_i64 : -2147483701_i64"),
    "bounds-drift-sub": ("if op == Op::Sub", "if op == Op::Mul"),
    "bounds-drift-way": ("from.span.with(Span.new(from.span.low + by.low, from.span.high + by.high))", "Span.new(from.span.low + by.low, from.span.high + by.high)"),
    "bounds-not-met": ("== (@step > 0_i64)", "!= (@step > 0_i64)"),
    "bounds-first-turn": ("begun.always_below? ||", "true ||"),
    "bounds-limits": ("stricter?(other, asked)", "stricter?(asked, other)"),
    "bounds-place": ("values.any? { |v| @places[v] >= 0 && !@dom.dominates?(@places[v], ahead) }", "false"),
    "bounds-round-up": ("size - 1_i64 - asked.fixed", "size - asked.fixed"),
    "bounds-nearest": ("[one, total]", "[total, one]"),
    "bounds-none": ("number(up ?", "number(!up ?"),
    "bounds-limit": ("IntPredicate::SLT : IntPredicate::SGT", "IntPredicate::SLE : IntPredicate::SGE"),
    "bounds-rest-quiet": ("asked.all? { |inst| pure?(inst) || (inst.op == Op::Load && !opaque?(inst)) }", "true"),
    "bounds-goes-on": ("= value(pair[0])", "= pair[0].args[at]"),
    "bounds-joins-once": (" unless joined.includes?(target)", ""),
    "bounds-index-from": ("[reckon(fixed), wide]", "[wide, reckon(fixed)]"),
    "bounds-way": ("known == 1 ? 0 : 1", "known == 1 ? 1 : 0"),
    "prove-said-not-to-wrap": ("(inst.aux_int & 2_i64) != 0_i64", "true"),
    "prove-one-way": ("(grown.as(Inst).aux_int & 2_i64) != 0_i64", "true"),
    "prove-one-way-side": ("by > 0_i64 ?", "by < 0_i64 ?"),
    "prove-unsigned-order": ("greater.lo >= 0_i64 && ", ""),
    "prove-product-fits": ("corner <= max_int(bits)", "corner <= max_int(bits) * 2_i64"),
    "prove-trunc-fits": ("range.hi <= max_int(bits)", "range.hi <= max_int(bits) * 2_i64"),
    "sink-written": ("written || ", ""),
    "sink-ahead-of-phi": (" && to.insts[0].op != Op::Phi", ""),
    "sink-dominates": ("@dom.dominates?(@to, home)", "true"),
    "index-sum": ("offset + sum[1]", "offset - sum[1]"),
    "index-sum-wraps": ("(sum.as(Inst).aux_int & 2_i64) != 0_i64", "true"),
    "trunc-in-range": ("not_negative?(i) ?", "true ?"),
    "shift-skip-canon": ("op == Op::Shl && (i.aux_int & 2_i64) != 0_i64", "op == Op::Shl"),
    "multiply-skip-canon": ("(i.aux_int & 2_i64) != 0_i64", "true"),
    "prove-corners": ("a.hi * b.lo", "a.lo * b.lo"),
    "pack-test": ("asked == IntPredicate::NE.value.to_i64", "asked == IntPredicate::NE.value.to_i64 || asked == IntPredicate::ULT.value.to_i64"),
    "pack-gathers-one-way": ("kind == op.value.to_i64 && read_once?(inst)", "true"),
    "pack-gathers-taken": ("inst.op == Op::Sub && from == 1", "false"),
    "pack-side-by-side": ("stepped.bits == type.bits", "stepped.bits >= type.bits"),
    "pack-writes": ("one.store? || other.store?", "one.store? && other.store?"),
    "pack-meets": ("apart > 0_i64 && apart < lanes.to_i64", "false"),
    "pack-begin-wide": ("return unless narrow?(begun)", "nil"),
    "pack-enough": ("[wide_bound, first]", "[first, wide_bound]"),
    "pack-apart": ("@lanes * pair[0].size - 1", "@lanes - 1"),
    "pack-nothing-yet": ("? -1_i64 : 0_i64", "? 0_i64 : 0_i64"),
    "pack-goes-on": ("[at, last_turn]", "[at, wide_bound]"),
    "packed-wide-leaf": ("@mf.new_wide_vreg if", "@mf.new_vreg(RegClass::Fpr) if"),
    "packed-wide-copy": ("@mf.vreg_wide[src] ? @mf.new_wide_vreg : ", ""),
    "packed-load-scale": ("a.scale if", "0 if"),
    "packed-store-scale": ("a.scale if", "0 if"),
    "packed-multiply-odd": ("packed_shuffle(b, 0xF5_i64)", "packed_shuffle(b, 0xE4_i64)"),
    "packed-multiply-order": ("packed_shuffle(even, 8_i64)", "packed_shuffle(even, 13_i64)"),
    "packed-sign-half": ("packed_shift(4_i64", "packed_shift(2_i64"),
    "packed-widen": ("signed ? 4_i64 : 2_i64", "2_i64"),
    "packed-narrow-words": ("0x6B_i64", "0x67_i64"),
    "packed-narrow-bytes": ("0x67_i64", "0x63_i64"),
    "packed-fold-half": ("0x4E_i64 : 0xB1_i64", "0x4E_i64 : 0x4E_i64"),
    "evict-collector-constraint": ("return none if @crossing[v] && (fp ? @pointer[v] : @fn.vreg_rematerializable[v])", "nil"),
}

ALIKE = {
    "asm-clears-scratch-cache": "no random function holds assembly: the gate's own programs",
    "asm-input-into-register": "no random function holds assembly: the gate's own programs",
    "asm-operand-register": "no random function holds assembly: the gate's own programs",
    "floor-ceil-direction": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "max-takes-the-larger": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "minmax-nan-second": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "round-half-away": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "round-keeps-sign": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "round-only-below-whole": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "sat-nan-is-zero": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "sat-narrow-upper-bound": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "sat-signed-upper-bound": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "sat-unsigned-negative-is-zero": "no random function rounds or picks the greater of two floats: check_fpint of native_amd64_codegen",
    "rip-relative-load": "no random function reads a global of its own: globals_addend of native_release_diff",
    "rip-relative-store": "no random function reads a global of its own: globals_addend of native_release_diff",
    "coalesce-distinct-inputs": "the allocator reaches it in the shapes of native_regalloc's fixtures alone",
    "fixed-fpr-provenance-unknown": "the allocator reaches it in the shapes of native_regalloc's fixtures alone",
    "liveness-clear-merged-source": "the allocator reaches it in the shapes of native_regalloc's fixtures alone",
    "liveness-kill-edge": "the allocator reaches it in the shapes of native_regalloc's fixtures alone",
    "physical-def-invalidates-reload": "the allocator reaches it in the shapes of native_regalloc's fixtures alone",
    "protect-staged-physical": "the allocator reaches it in the shapes of native_regalloc's fixtures alone",
    "stack-share-align": "the random functions' places in the frame never make it matter: stack-share's fixtures",
    "stack-share-onto-itself": "the random functions' places in the frame never make it matter: stack-share's fixtures",
    "stack-share-private": "the random functions' places in the frame never make it matter: stack-share's fixtures",
    "stack-share-read-between": "the random functions' places in the frame never make it matter: stack-share's fixtures",
    "narrow-range": "the gate's fixture alone",
    "overflow-exact-product": "the gate's fixture alone",
    "bounds-drift-sub": "no random loop takes a number away that is not known: shifted_pairs of native_release_diff",
    "plain-flag-read": "cost: a sum is made beside the checked one, whose flag is read as before",
    "bounds-one-way-left": "cost: a phi of one way is its value",
    "choose-read-once": "cost: the halves are made beside the choice",
    "most-read-once": "cost: the pairs are made beside the answer",
    "most-joined-alone": "cost: the pairs are made beside the answer",
    "rejoin-leads-here-alone": "every place the check reads may be read on any way",
    "ask-elsewhere": "cost: a compare is made again where it stands",
    "ask-number": "cost: two values live on in the place of one",
    "low-half-shifted": "cost: a shift reads the low bits of its count alone",
    "copy-made-for-it": "cost: the struct is put together beside the copy",
    "sum-apart": "cost: which of two sums is made first",
    "ends-carried": "cost: which operand is written over",
    "ends-here": "cost: which operand is written over",
    "moved-aside": "cost: which value is worth a register",
    "bounds-not-met": "cost: a loop that has gone past the number does not meet it either, and the copy runs there alone",
    "bounds-joins-once": "a switch that leaves a loop for one block by several cases, with a phi there: the walk fixture alone",
    "bounds-worth": "cost: a copy of a loop is right however few turns it runs",
    "coldness-seldom": "cost: which value is worth a register",
    "coldness-goes-on": "cost: which value is worth a register",
    "coldness-turns": "cost: which value is worth a register",
    "pack-fills": "the back end refuses a vector of two bytes: the pack fixture alone",
    "pack-index-wraps": "no two elements a loop reads lie 2^32 of them apart",
    "packed-either-first": "cost: a copy more",
    "packed-wide-copy": "the copy a phi takes lives from the end of a turn to its move, and a register is free for it there",
    "bounds-gathers-turns": "no run of the check goes a thousand million turns",
    "memory-update-width": "the selector does no 64-bit value's work in 32 bits: the memory_update fixture alone",
    "word-run-routine": "a copy of eight words at most, outside memcpy, reads all of them before it writes one, as the run did",
    "choice-known": "cost: a choice of two values is right as a select too",
    "choice-expected": "cost: the select is right, a likely way is only the cheaper one",
    "inline-settled-argument": "cost: which calls are worth taking in",
    "loop-site-limit": "cost: which calls are worth taking in",
    "wrapper-size": "cost: which calls are worth taking in",
    "entry-one-call": "cost: both calls copied are right",
    "tag-loop": "cost: later passes know a loop by the test at its head",
    "idiom-aligned": "cost: either way copies right",
    "idiom-called": "cost: either way copies right",
    "idiom-written-out": "cost: either way copies right",
    "thread-copied": "cost: a call copied to two ways runs on one of them",
    "thread-run-copied": "cost: a call copied to two ways runs on one of them",
    "thread-jump": "cost: a jump to a jump",
    "reload-frame-operand": "cost: a load more",
    "reload-carried": "cost: a load more",
    "cheap-caller-save": "cost: which register is the cheaper",
    "evict-gain": "cost: which value is worth a register",
    "caller-save-cost": "cost: which value is worth a register",
    "copy-holds-slot": "cost: a store more",
    "address-folded-liveness": "the registers an address folded before reads are none of the next one's: a write to them ends the first",
    "bit-test-register": "the selector's `and` of a value and itself names the value, not the copy",
    "copied-sum-other": "the selector's sum of a value and itself names the value, not the copy",
    "carried-bit-operands": "the selector's sum of a value and itself names the value, not the copy",
    "entry-way-quiet": "by contract: a load that faults ahead of the call or the write that stands before it ends the program too",
    "guard-test-alone": "cost: in a loop that writes no array's field the head may hold a division besides, which answers or ends the program ahead of the loop as in it",
    "range-bound-wraps": "simplify has settled a compare nothing passes",
    "rbp-saved-at-entry": "the code is right and the unwind table alone tells of it: native_backtrace",
    "wide-spill-access": "a 16-byte value lives from its load to its store, and 16 registers are free for it: the wide_spill fixture alone",
    "guard-way-value": "a way out entered from the head alone has no phi: simplify has put its one value in its place",
    "shared-slot-forgets": "a copy into a slot of its source's is the first place its target lives at: only a block entered from one laid out behind it holds the old value, and the reload_carried fixture alone has one",
    "stack-share-twin": "a slot of which a copy fills a part has the rest written before or behind the copy, and the two slots meet there",
    "thread-loop": "the end of a turn knows the answer from a test around the loop or in it, and prove has settled the others by that one",
    "thread-run-loop": "the end of a turn knows the answer from a test around the loop or in it, and prove has settled the others by that one",
    "thread-run-way-out": "cost: a loop gets a second end, right as it is; where the run's own first block is meant, thread-run-loop asks it too",
    "float-loop-quiet": "cost: a constant kept over a call lies in the frame",
    "kept-range": "a table of other numbers ends the compiler with its own message: no program is wrong",
    "simplify-left-uses": "cost: a value read once is taken for one read twice",
    "loop-test-turns": "cost: a jump a turn",
    "word-run-plain": "by contract: the library's memcpy makes no volatile access",
    "word-run-order": "by contract: no memcpy stores a word it did not load from that place",
    "word-run-consecutive": "by contract: no memcpy stores a word it did not load from that place",
    "idiom-skip-routines": "by contract: only the build of memmove and memset themselves would call themselves",
    "wrap-same-index": "cost: the select picks as the branch did whatever the test asks",
    "wrap-no-flags": "nothing reads the sum on the way it may overflow, and a select hands that on to nobody",
    "words-padding": "a read of padding has no one answer: the sroa fixture alone",
    "narrow-align": "neither machine asks a plain load for its alignment: the fixture alone",
    "wide-spill-slot": "a 16-byte value lives from its load to its store, and 16 registers are free for it: the wide_spill fixture alone",
    "reload-every-way": "no lowering leaves a load between two branches that end a block: the fixture alone",
}


def gate_mutants():
    """The mutants the gates hold, by file: pairs of the text replaced and its replacement."""
    found = collections.defaultdict(list)
    for path in sorted(glob.glob(str(REPO / "bench/native_*_exercise.sh"))):
        text = re.sub(r"\\\n", " ", Path(path).read_text())
        text = re.sub(r"\$'((?:[^'\\]|\\.)*)'", lambda m: shlex.quote(m[1].encode().decode("unicode_escape")), text)
        named = dict(re.findall(r'(?m)^\s*([A-Z_]+)="?([^"\s]*\.iyi)"?$', text))
        for call in re.finditer(r"(?m)^\s*(?:[A-Z0-9_]+=\S+ )*(prove\w*|mut\w*|[a-z_]*mutation\w*)\s", text):
            words = shlex.shlex(text[call.end():call.end() + 8000], posix=True)
            words.whitespace_split, words.commenters, arguments = True, "", []
            try:
                for word in words:
                    if word in ("--", "||", "&&") or len(arguments) > 7:
                        break
                    arguments.append(word)
            except ValueError:
                pass
            for k, word in enumerate(arguments):
                variable = re.fullmatch(r"\$\{?([A-Z_]+)\}?", word)
                name = (named.get(variable[1], "") if variable else word).replace("$REPO/", "")
                if name.endswith(".iyi") and (REPO / name).exists():
                    found[name].append(arguments[k + 1:])
                    break
    return found


def rules():
    """Every named line that has a mutant: (name, file, the text replaced, its replacement)."""
    gates, made = gate_mutants(), {}
    for place in PLACES:
        for path in sorted((REPO / place).rglob("*.iyi")):
            name, text = str(path.relative_to(REPO)), path.read_text()
            lines = {m[1]: line for line in text.splitlines() if (m := NAME.search(line))}
            for rule in MUTANTS.keys() & lines.keys():
                made[rule] = (name, *MUTANTS[rule])
            for arguments in gates[name]:
                for old, new in zip(arguments, arguments[1:]):
                    if text.count(old) == 1 and old != new:
                        at = text.index(old)
                        near = text[text.rfind("\n", 0, at) + 1:text.find("\n", at + len(old) - 1)]
                        for line in near.splitlines():
                            if m := NAME.search(line):
                                made.setdefault(m[1], (name, old, new))
                        break
    return made


def broken(rule, name, old, new):
    text = (REPO / name).read_text()
    if text.count(old) == 1:
        return text.replace(old, new)
    line = next(line for line in text.splitlines() if (m := NAME.search(line)) and m[1] == rule)
    if line.count(old) != 1:
        raise SystemExit(f"{rule}: its mutant's text is not in its line")
    return text.replace(line, line.replace(old, new), 1)


class Audit:
    def __init__(self, work, iyi, llc, jobs):
        self.work, self.iyi, self.llc, self.jobs = Path(work).resolve(), iyi, llc, jobs
        self.source = self.work / "source"
        (self.work / "tmp").mkdir(parents=True, exist_ok=True)
        self.environment = {**os.environ, "IYI_COMPILER_THREADS": "1", "TMPDIR": str(self.work / "tmp"), "IYI_CACHE_DIR": str(self.work / "cache"), "IYI_PATH": str(self.source / "src")}
        self.copy()
        for tool in ("ir_opt", "native_cg"):
            if self.build(tool, self.work / tool):
                raise SystemExit(f"{tool} did not build")
        for check in dict.fromkeys((kind, first, last) for kind, first, last, _ in FUNCTIONS):
            # Answers of an earlier run are taken when the sound tools still give them: a generator that changed writes other texts.
            sound = (self.work / "ir_opt", self.work / "native_cg", *check, "release")
            if not self.known(check).exists() or self.functions(*sound):
                if self.functions(*sound, "--write"):
                    self.known(check).unlink(missing_ok=True)
                    raise SystemExit(f"the sound tools fail {check}")

    def copy(self):
        shutil.rmtree(self.source, ignore_errors=True)
        shutil.copytree(REPO / "src", self.source / "src")

    def sh(self, *command):
        return subprocess.run([str(c) for c in command], env=self.environment, capture_output=True, text=True, errors="replace")

    def build(self, tool, to):
        return self.sh(self.iyi, "build", "-o", to, self.source / f"src/compiler/tools/{tool}.iyi").returncode

    def known(self, check):
        return self.work / f"known-{check[0]}-{check[1]}"

    def functions(self, optimizer, back_end, kind, first, last, passes, *more):
        """How many functions of a kind come out wrong, or that the tools failed; None for neither."""
        made = self.sh("python3", REPO / "bench/native_code_flow.py", self.work / "run", optimizer, back_end, self.llc, first, last,
                       "--kind", kind, "--passes", passes, "--batch", "50", "--jobs", self.jobs, "--known", self.known((kind, first)), *more)
        count = re.search(r" functions, (\d+) wrong", made.stdout)
        return None if made.returncode == 0 else f"{count[1] if count else 'all'} wrong"

    def seen(self, name, optimizer, tool):
        if optimizer:
            for passes in GRAPHS:
                made = self.sh("python3", REPO / "bench/native_opt_flow.py", tool, passes, 0, 4000)
                if made.returncode and re.search(r", [1-9]\d* wrong", made.stdout):
                    return f"graphs through {passes}"
        elif "regalloc" in name:
            walk = self.work / "walk"
            if self.sh(self.iyi, "build", "-o", walk, REPO / "bench/fixtures/native_regalloc/allocation_walk.iyi").returncode == 0:
                if not re.search(r"wrong 0\b", self.sh(walk).stdout):
                    return "allocation walk"
        for kind, first, last, passes in FUNCTIONS if optimizer else BACK_END:
            wrong = self.functions(tool if optimizer else self.work / "ir_opt", self.work / "native_cg" if optimizer else tool, kind, first, last, passes)
            if wrong:
                return f"{kind} functions, {'release' if passes == 'release' else 'default' if passes else 'no passes'}: {wrong}"
        return "NOT SEEN"

    def rule(self, rule, name, old, new):
        self.copy()
        (self.source / name).write_text(broken(rule, name, old, new))
        optimizer = name.startswith("src/compiler/ir/") and rule not in ASKED_BY_BACK_END
        if self.build("ir_opt" if optimizer else "native_cg", self.work / "mutant"):
            return "DOES NOT BUILD"
        return self.seen(name, optimizer, self.work / "mutant")


def main():
    made = rules()
    if sys.argv[1:2] == ["list"]:
        for rule, (name, _, _) in sorted(made.items(), key=lambda item: (item[1][0], item[0])):
            print(f"{rule}\t{name}\t{ALIKE.get(rule, '')}")
        return 0
    if sys.argv[1:2] != ["run"] or len(sys.argv) < 5:
        print(__doc__)
        return 2
    options = dict(zip(sys.argv[5::2], sys.argv[6::2]))
    part, parts = (int(n) for n in options.get("--part", "0/1").split("/"))
    audit = Audit(*sys.argv[2:5], options.get("--jobs", "2"))
    table = audit.work / "audit.tsv"
    done = {line.split("\t")[0] for line in table.read_text().splitlines()} if table.exists() else set()
    missed = 0
    for k, (rule, mutant) in enumerate(sorted(made.items())):
        if k % parts != part or rule in done or rule in ALIKE or not re.search(options.get("--rules", ""), rule):
            continue
        what = audit.rule(rule, *mutant)
        missed += what in ("NOT SEEN", "DOES NOT BUILD")
        with open(table, "a") as out:
            out.write(f"{rule}\t{mutant[0]}\t{what}\n")
        print(f"{rule}: {what}", flush=True)
    return 1 if missed else 0


if __name__ == "__main__":
    sys.exit(main())
