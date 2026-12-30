#!/usr/bin/env python3
"""Turn C2SP/wycheproof ML-DSA JSON vectors into the TSVs
bench/std_mldsa_exercise.iyi reads, for ML-DSA-44, ML-DSA-65 and ML-DSA-87.

    python3 bench/std_mldsa_exercise_vectors.py DIR_WITH_JSON OUT_DIR

DIR_WITH_JSON holds mldsa_{44,65,87}_verify_test.json and
mldsa_{44,65,87}_sign_seed_test.json (from https://github.com/C2SP/wycheproof,
testvectors_v1). Writes mldsa{44,65,87}_verify.tsv (id, pk, msg, sig, ctx,
result) and mldsa{44,65,87}_sign.tsv (id, seed, pk, msg, ctx, rnd, mu, sig,
result, comment).
"""
import json
import os
import sys

def main(src, out):
    os.makedirs(out, exist_ok=True)
    for lv in ("44", "65", "87"):
        with open(os.path.join(src, "mldsa_%s_verify_test.json" % lv)) as f:
            j = json.load(f)
        rows = []
        for g in j["testGroups"]:
            pk = g["publicKey"]
            for t in g["tests"]:
                rows.append("\t".join([str(t["tcId"]), pk, t.get("msg", ""), t.get("sig", ""),
                                       t.get("ctx", ""), t.get("result", "")]))
        with open(os.path.join(out, "mldsa%s_verify.tsv" % lv), "w") as f:
            f.write("\n".join(rows) + "\n")
        with open(os.path.join(src, "mldsa_%s_sign_seed_test.json" % lv)) as f:
            j = json.load(f)
        rows = []
        for g in j["testGroups"]:
            for t in g["tests"]:
                rows.append("\t".join([str(t["tcId"]), g.get("privateSeed") or "", g.get("publicKey") or "",
                                       t.get("msg", ""), t.get("ctx", ""), t.get("rnd", ""),
                                       t.get("mu", ""), t.get("sig", ""), t.get("result", ""),
                                       t.get("comment", "").replace("\t", " ")]))
        with open(os.path.join(out, "mldsa%s_sign.tsv" % lv), "w") as f:
            f.write("\n".join(rows) + "\n")
        print("ML-DSA-%s: %d sign rows" % (lv, len(rows)))

if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    main(sys.argv[1], sys.argv[2])
