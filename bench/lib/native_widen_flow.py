#!/usr/bin/env python3
"""native_widen_flow.py: the functions that native_code_flow.py --kind widen checks.

The packed loops of bench/lib/native_loop_flow.py, over numbers of 8, 16 and 32 bits, that also sum numbers extended with or
without their sign to twice the width: what a turn of a packed loop takes of them a half of a register at a time.
"""
import native_loop_flow as loop
import native_rule_flow as rule

OUTSIDE = loop.OUTSIDE
for_target, sources = loop.for_target, loop.sources


class WidenFunction(loop.LoopFunction):
    def statement(self, depth):
        if depth > 1 or self.rng.random() < .25:
            rule.RuleFunction.statement(self, depth)
            return
        self.budget -= 5
        self.lanes(widen=True)


def module(first, last):
    return rule.module(first, last, WidenFunction, loop.HEADER)
