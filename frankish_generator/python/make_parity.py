#!/usr/bin/env python3
"""Write results/parity.json: every shipped intent plus seeded random ones, with Python's answers.
matlab/validate_frankish.m replays the file and must agree word for word."""
import json
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from frankish import DATA, Frankish, FrankishError  # noqa: E402

N, SEED = 1500, 455


def load(name):
    with open(os.path.join(DATA, name), encoding="utf-8") as f:
        return json.load(f)


def random_intents(fr, n, rng):
    """Random words from the whole lexicon, so the rule-derived forms get exercised."""
    pool = {p: ["#%d" % w["id"] for w in fr.words.values() if w["pos"] == p] for p in ("noun", "verb", "adjective")}
    persons = ["1sg", "2sg", "3sg.m", "3sg.f", "3sg.n", "1pl", "2pl", "3pl"]
    chance = lambda p: rng.random() < p

    def np(depth=0):
        if chance(.25):
            return rng.choice(persons)
        x = {"n": rng.choice(pool["noun"])}
        if chance(.3):
            x["pl"] = True
        r = rng.random()
        if r < .4:
            x["det"] = "def"
        elif r < .55:
            x["poss"] = rng.choice(persons)
        elif r < .65 and not depth:
            x["gen"] = {"n": rng.choice(pool["noun"])}
        if chance(.3):
            x["adj"] = [rng.choice(pool["adjective"])]
        if chance(.1) and not depth:
            x["rel"] = {"verb": rng.choice(pool["verb"]), "subj": "rel", "tense": "past"}
        return x

    def clause():
        c = {"verb": rng.choice(pool["verb"]), "subj": np()}
        if chance(.4):
            c["tense"] = "past"
        if chance(.6):
            c["obj"] = np()
        if chance(.2):
            c["iobj"] = np(1)
        if chance(.2):
            c["neg"] = True
        if chance(.15):
            c["modal"] = rng.choice(["skulan", "mugan", "willjan", "kunnan"])
        elif chance(.1):
            c["passive"] = True
        if chance(.4):
            c["adv"] = [{"prep": rng.choice(list(fr.g["prep"])), "np": np(1), "dir": chance(.5)}]
        return c

    for _ in range(n):
        c = clause()
        r = rng.random()
        if r < .12:
            c["type"] = "question"
        elif r < .2:
            c["type"] = "wish"
        elif r < .3:
            c["type"], c["subj"] = "command", rng.choice(["2sg", "2pl"])
        elif r < .4 and "obj" in c:
            c["front"] = "obj"
        elif r < .55:
            c["sub"] = dict(clause(), conj=rng.choice(["oƀ", "þan", "ēr", "hwanda", "sō"]))
        yield c


TYPOS = [                                              # each must be refused, with the same advice in both
    {"question": True, "verb": "sehan", "subj": "2sg"},
    {"type": "qestion", "verb": "sehan", "subj": "2sg"},
    {"verb": "sehan", "subject": "1sg", "obj": "swerd"},
    {"verb": "sehan", "subj": "1sg", "ojb": "swerd"},
    {"verb": "sehan", "subj": "1sg", "past": True},
    {"verb": "sehan", "subj": "1sg", "tense": "future"},
    {"verb": "sehan", "subj": "1sg", "pl": True, "obj": {"n": "wolf", "plural": True}},
    {"verb": "sehan", "subj": "1sg", "obj": {"n": "wolf", "dett": "def", "Adj": ["ald"]}},
    {"verb": "sehan", "subj": "1sg", "obj": {"noun": "wolf"}},
    {"verb": "sehan", "subj": "1sg", "obj": {"n": "wolf", "adj": [{"adj": "ald", "degree": "comp"}]}},
    {"verb": "wesan", "subj": "1sg", "pred": {"adj": "ald", "deg": "more"}},
    {"verb": "slāpan", "subj": "1sg", "adv": [{"prep": "in", "np": {"n": "naht", "artcle": "def"}, "direction": True}]},
    {"verb": "slāpan", "subj": "1sg", "adv": [{"seq": [{"prep": "in", "nnp": "naht"}], "zzz": 1}]},
    {"verb": "slāpan", "subj": "1sg", "sub": {"conj": "þan", "verb": "kweman", "subj": "2sg", "psition": "after"}},
    {"verb": "sehan", "subj": "1sg", "obj": {"n": "man", "rel": {"verb": "kweman", "subj": "rel", "tens": "past"}}},
    {"verb": "witan", "subj": "1sg", "that": {"verb": "kweman", "subj": "2sg", "front": "subj"}},
    {"coord": [{"verb": "kweman", "subj": "1sg"}, {"verb": "sehan", "objj": "swerd"}], "verb": "sehan"},
    {"type": "fragment", "np": {"n": "swerd", "xylophone": 1}, "verb": "sehan"},
    {"verb": "sehan", "subj": {"and": [{"n": "man", "dte": "def"}, "1sg"], "pl": True}, "obj": {"wh": "hwat", "det": "def"}},
]


def main():
    base = Frankish()
    items = [("corpus %d" % r["id"], r["intent"]) for r in load("corpus_intents.json")["sentences"]]
    items += [(r["command"], r["intent"]) for r in load("sovereign_commands.json")]
    items += [(r["english"], r["intent"]) for r in load("novel_intents.json")]
    items += [("random %d" % i, c) for i, c in enumerate(random_intents(base, N, random.Random(SEED)))]
    items += [("circumflex %d" % i, c) for i, c in enumerate([
        {"verb": "grîpan", "subj": "1sg", "obj": {"n": "lîsta", "adj": ["lâri"]}}, {"verb": "sehan", "subj": "1sg", "obj": "xâx"}])]
    items += [("typo %d" % i, c) for i, c in enumerate(TYPOS)]
    rows, said = [], 0
    for reg in ("full", "plain"):
        fr = Frankish(register=reg)
        for name, intent in items:
            row = {"name": name, "register": reg, "intent": json.dumps(intent, ensure_ascii=False)}
            try:
                g = fr.generate(intent)
                said += 1
                row.update(frankish=g["frankish"], phonemic=g["phonemic"], phonetic=g["phonetic"],
                           words=" ".join("%s|%d|%s|%s" % (w["form"], w["id"], w["cell"], "/".join(w["alts"])) for w in g["words"]),
                           sources=";".join(w["source"] for w in g["words"]), error="")
            except FrankishError as e:
                row.update(frankish="", phonemic="", phonetic="", words="", sources="", error=str(e))
            rows.append(row)
    path = os.path.join(DATA, "..", "results", "parity.json")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write("[\n" + ",\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n]\n")
    print("parity set: %d cases, %d spoken, %d refused" % (len(rows), said, len(rows) - said))


if __name__ == "__main__":
    main()
