#!/usr/bin/env python3
"""Turn C2SP/wycheproof ML-DSA-44 JSON vectors into the TSVs
bench/mldsa_wycheproof.iyi reads.

    python3 bench/mldsa_wycheproof_vectors.py DIR_WITH_JSON OUT_DIR

DIR_WITH_JSON holds mldsa_44_verify_test.json and
mldsa_44_sign_seed_test.json (from https://github.com/C2SP/wycheproof, testvectors_v1).
Writes mldsa44_verify.tsv (id, pk, msg, sig, ctx, result) and
mldsa44_sign.tsv (id, seed, pk, msg, ctx, rnd, mu, sig, result, comment).
"""
import json
import os
import sys

def main(src, out):
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(src, "mldsa_44_verify_test.json")) as f:
        j = json.load(f)
    rows = []
    for g in j["testGroups"]:
        pk = g["publicKey"]
        for t in g["tests"]:
            rows.append("\t".join([str(t["tcId"]), pk, t.get("msg", ""), t.get("sig", ""),
                                   t.get("ctx", ""), t.get("result", "")]))
    with open(os.path.join(out, "mldsa44_verify.tsv"), "w") as f:
        f.write("\n".join(rows) + "\n")
    with open(os.path.join(src, "mldsa_44_sign_seed_test.json")) as f:
        j = json.load(f)
    rows = []
    for g in j["testGroups"]:
        for t in g["tests"]:
            rows.append("\t".join([str(t["tcId"]), g.get("privateSeed") or "", g.get("publicKey") or "",
                                   t.get("msg", ""), t.get("ctx", ""), t.get("rnd", ""),
                                   t.get("mu", ""), t.get("sig", ""), t.get("result", ""),
                                   t.get("comment", "").replace("\t", " ")]))
    with open(os.path.join(out, "mldsa44_sign.tsv"), "w") as f:
        f.write("\n".join(rows) + "\n")

if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    main(sys.argv[1], sys.argv[2])
