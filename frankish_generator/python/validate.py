#!/usr/bin/env python3
"""Four tests of the generator. Writes results/validation_python.json and prints a summary.

A corpus     intents of the prose corpus -> do we get the recorded sentence back?
B paradigms  hide every stored cell, derive it by rule, compare
C ipa        spelling-to-sound rules vs the lexicon's own hand-written IPA
D coverage   how much of the lexicon can be inflected at all
"""
import json
import os
import re
import sqlite3
import sys
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # needed under python3 -I
from frankish import DATA, DEFAULT_DB, Frankish, FrankishError, units  # noqa: E402

OUT = os.path.join(DATA, "..", "results")


def tokens(s):
    return re.sub(r"[^\w\s-]", " ", s.lower()).split()


def corpus(con):
    with open(os.path.join(DATA, "corpus_intents.json"), encoding="utf-8") as f:
        rows = json.load(f)["sentences"]
    gold = dict(con.execute("SELECT id, frankish FROM sentences"))
    xref = {i: x for i, x in con.execute("SELECT id, xref_id FROM words WHERE xref_id IS NOT NULL")}
    order = defaultdict(list)
    for sid, wid in con.execute("SELECT sentence_id, word_id FROM sentence_words ORDER BY sentence_id, position"):
        wid = 184 if wid == 1988 else wid      # 'and' is linked to the noun endi 'end' in the database
        order[sid].append(xref.get(wid, wid))
    out = {}
    for reg in ("full", "plain"):
        fr, res = Frankish(register=reg), []
        links = []
        for row in rows:
            sid = row["id"]
            r = {"id": sid, "gold": gold[sid]}
            try:
                g = fr.generate(row["intent"])
            except FrankishError as e:
                r.update(status="refused", got=str(e), diff=[], order=False)
                res.append(r)
                continue
            want, got = tokens(gold[sid]), [w["form"] for w in g["words"]]
            alts = [[w["form"]] + w["alts"] for w in g["words"]]
            same_len = len(want) == len(got)
            if g["frankish"] == gold[sid]:
                st = "identical"
            elif want == got:
                st = "same words"
            elif same_len and all(a in b for a, b in zip(want, alts)):
                st = "licensed variant"
            else:
                st = "different"
            src = [w["source"] for w in g["words"]]
            diff = ([{"corpus": a, "generated": b[0], "source": c} for a, b, c in zip(want, alts, src) if a not in b]
                    if same_len else [{"corpus": " ".join(want), "generated": " ".join(got), "source": "length"}])
            ids = [xref.get(w["id"], w["id"]) for w in g["words"]]
            if same_len and want == got:                    # same text, so any id difference is a link problem
                links += [[sid, a, i, j] for a, i, j in zip(want, order[sid], ids) if i != j]
            r.update(status=st, got=g["frankish"], diff=diff,
                     order=want == got or ids == order[sid])
            res.append(r)
        out[reg] = res
    return out, links


def paradigms():
    fr = Frankish()
    slots = fr.g["slots"]
    vslots = list(fr.g["verb"]["strong"])
    tally, misses, refused = defaultdict(Counter), [], []
    for w in fr.words.values():
        if w["pos"] in ("noun", "name") and w["gen_sg"]:
            todo, fn = slots, fr.derive_noun
            cls = fr.noun_gender(w) + "_" + (w["headword"][-1] if w["headword"][-1] in "aiou" else "C")
        elif w["pos"] == "verb" and w["pres_3sg"]:
            todo, fn, cls = vslots, fr.derive_verb, w["gender_class"]
        else:
            continue
        for s in todo:
            want = fr.cell(w, s)
            if not want:
                continue
            try:
                got = fn(w, s)[0]
            except FrankishError:
                tally[cls]["refused"] += 1
                refused.append(w["headword"])
                continue
            loose = lambda x: re.sub("[tdð]$", "T", x)
            k = "right" if got in want else "t/d only" if loose(got) in map(loose, want) else "wrong"
            tally[cls][k] += 1
            if k == "wrong":
                misses.append([w["headword"], s, want[0], got])
    return tally, misses, sorted(set(refused))


def ipa(con):
    good, bad = 0, []
    for h, p in con.execute("SELECT trim(headword), ipa FROM words WHERE ipa IS NOT NULL AND headword IS NOT NULL"):
        known = Frankish.ipa_units(p)[0]
        got = Frankish.g2p(units(h.lower().replace(" ", "")))
        # ɛ/e and ɔ/o depend on etymology (rules 15, 18), which spelling does not show
        n = lambda x: "".join(x).replace("ɛ", "e").replace("ɔ", "o").replace("ɑ", "a")
        if n(known) == n(got):
            good += 1
        else:
            bad.append([h, "".join(known), "".join(got)])
    return good, bad


def coverage():
    fr = Frankish()
    c, why = defaultdict(Counter), {}
    for w in fr.words.values():
        if w["pos"] in ("noun", "name"):
            probe, fn, stored = "dat_sg", fr.derive_noun, w["gen_sg"]
        elif w["pos"] == "verb":
            probe, fn, stored = "past_3pl", fr.derive_verb, w["pres_3sg"]
        else:
            continue
        if stored:
            c[w["pos"]]["stored"] += 1
            continue
        try:
            fn(w, probe)
            c[w["pos"]]["derived"] += 1
        except FrankishError as e:
            c[w["pos"]]["refused"] += 1
            why["%s #%d" % (w["headword"], w["id"])] = str(e)
    return c, why


def main():
    con = sqlite3.connect("file:%s?mode=ro" % os.path.abspath(DEFAULT_DB), uri=True)
    a, links = corpus(con)
    print("A. CORPUS  (%d prose sentences)" % len(a["full"]))
    kinds = ["identical", "same words", "licensed variant", "different", "refused"]
    for reg, res in a.items():
        c = Counter(r["status"] for r in res)
        print("   %-6s" % reg + "  ".join("%s %d" % (k, c[k]) for k in kinds) +
              "  | word order right %d" % sum(r["order"] for r in res))
    ok = {r["id"] for res in a.values() for r in res if r["status"] in kinds[:3]}
    print("   reproduced in at least one register: %d/%d" % (len(ok), len(a["full"])))
    left = [d for r in a["plain"] if r["id"] not in ok for d in r["diff"]]
    print("   in the rest, %d words differ; for %d of them the database cell itself disagrees with the sentence"
          % (len(left), sum(d["source"] == "stored" for d in left)))
    print("   sentence_words links that point at a different word: %d" % len(links))
    b, misses, refused = paradigms()
    print("B. PARADIGMS with the stored cells hidden")
    tot = Counter()
    for k in sorted(b):
        tot += b[k]
        n = sum(b[k].values())
        print("   %-20s %4d/%4d right  %s" % (k, b[k]["right"], n, dict((x, y) for x, y in b[k].items() if x != "right")))
    print("   total %d/%d right, %d more differ only in final t/d" % (tot["right"], sum(tot.values()), tot["t/d only"]))
    good, bad = ipa(con)
    print("C. IPA     %d/%d headwords match the lexicon's IPA" % (good, good + len(bad)))
    d, why = coverage()
    print("D. COVERAGE", {k: dict(v) for k, v in d.items()})
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "validation_python.json"), "w", encoding="utf-8") as f:
        json.dump({"corpus": a, "links": links, "paradigm_tally": b, "paradigm_misses": misses, "paradigm_refused": refused,
                   "ipa_mismatches": bad, "refused": why}, f, ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()
