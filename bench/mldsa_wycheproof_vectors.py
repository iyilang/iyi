#!/usr/bin/env python3
"""Turn C2SP/wycheproof ML-DSA JSON vectors into the TSVs
bench/mldsa_wycheproof.iyi reads, for ML-DSA-44, ML-DSA-65 and ML-DSA-87.

    python3 bench/mldsa_wycheproof_vectors.py DIR_WITH_JSON OUT_DIR [--subset]

DIR_WITH_JSON holds mldsa_{44,65,87}_verify_test.json and
mldsa_{44,65,87}_sign_seed_test.json (from https://github.com/C2SP/wycheproof,
testvectors_v1). Writes mldsa{44,65,87}_verify.tsv (id, pk, msg, sig, ctx,
result) and mldsa{44,65,87}_sign.tsv (id, seed, pk, msg, ctx, rnd, mu, sig,
result, whether the case has a message). --subset keeps the first case of
each first flag, which is what bench/std_mldsa_fixture vendors.
"""
import json
import os
import sys


def pick(cases, subset):
    """Every case, or the first of each first flag."""
    if not subset:
        return cases
    seen = {}
    for group, test in cases:
        seen.setdefault((test.get("flags") or [""])[0], (group, test))
    return list(seen.values())


def main(src, out, subset):
    os.makedirs(out, exist_ok=True)
    for lv in ("44", "65", "87"):
        for kind, name in (("verify", "verify"), ("sign", "sign_seed")):
            with open(os.path.join(src, "mldsa_%s_%s_test.json" % (lv, name))) as f:
                data = json.load(f)
            cases = [(group, test) for group in data["testGroups"] for test in group["tests"]]
            rows = []
            for g, t in pick(cases, subset):
                if kind == "verify":
                    row = [g["publicKey"], t.get("msg", ""), t.get("sig", ""), t.get("ctx", ""), t["result"]]
                else:
                    row = [g.get("privateSeed") or "", g.get("publicKey") or "", t.get("msg", ""),
                           t.get("ctx", ""), t.get("rnd", ""), t.get("mu", ""), t.get("sig", ""),
                           t["result"], "1" if "msg" in t else "0"]
                rows.append("\t".join([str(t["tcId"])] + row))
            path = os.path.join(out, "mldsa%s_%s.tsv" % (lv, kind))
            with open(path, "w", newline="\n") as f:
                f.write("\n".join(rows) + "\n")
            print("ML-DSA-%s: %d %s rows" % (lv, len(rows), kind))


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--subset"]
    if len(args) != 2:
        print(__doc__)
        sys.exit(2)
    main(args[0], args[1], "--subset" in sys.argv)
