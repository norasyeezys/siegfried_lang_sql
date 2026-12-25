#!/usr/bin/env python3
"""Frankish sentence generator: semantic intent -> 5th-c. Ripuarian Frankish + IPA.

intent -> syntactic frame -> inflection -> surface string -> phonemic /IPA/ -> phonetic [IPA]

Deterministic. Reads siegfried_lang.sqlite read-only. Twin of matlab/FrankishGenerator.m;
both read data/grammar.json, so change the linguistics there, not in the code.

    python3 -I python/frankish.py '{"verb":"sehan","subj":"1sg","obj":"swerd"}'
    python3 -I python/frankish.py --command "fetch sword"
"""
import argparse
import json
import os
import re
import sqlite3
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "..", "data")
DEFAULT_DB = os.path.join(HERE, "..", "..", "siegfried_lang.sqlite")

V = "aāâeēêëiīîoōôuūû"
CASES = ["nom", "gen", "dat", "acc"]
IPA_VOWELS = "aeiouɛɔyøɑ"
VOICED = set("aeiouɛɔyøɑbdgɣβðmnŋlrwjʝ")
FRONT = set("ieɛyø")
LONG = {"ā": "aː", "â": "aː", "ē": "eː", "ê": "eː", "ë": "eː", "ī": "iː", "î": "iː",
        "ō": "oː", "ô": "ɔː", "ū": "uː", "û": "uː"}
CONS = {"þ": "θ", "ƀ": "β", "đ": "ð", "z": "ts"}


class FrankishError(ValueError):
    """The intent cannot be said with what the database records."""


def aslist(x):
    if x is None:
        return []
    return x if isinstance(x, list) else [x]


def degem(s):
    return s[:-1] if len(s) > 1 and s[-1] == s[-2] else s


def edits(a, b):
    """Edit distance between two option names; swapping two neighbours counts as one."""
    prev, row = [], list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        old, prev, row = prev, row, [i]
        for j, y in enumerate(b, 1):
            row.append(min(prev[j] + 1, row[-1] + 1, prev[j - 1] + (x != y)))
            if i > 1 and j > 1 and x == b[j - 2] and y == a[i - 2]:
                row[-1] = min(row[-1], old[j - 2] + 1)
    return row[-1]


def nearest(name, options):
    """The option that was probably meant, or ''."""
    name = name.lower()
    inside = [o for o in options if name.startswith(o) or (len(name) > 2 and o.startswith(name))]
    if inside:                                              # subject -> subj, plural -> pl
        return max(inside, key=len)
    best = min(options, key=lambda o: edits(name, o))
    return best if edits(name, best) <= (1 if len(name) < 5 else 2) and edits(name, best) < len(best) else ""


def units(word):
    """Split spelling into units; a doubled letter is one unit."""
    out = []
    for ch in word:
        if out and out[-1] == ch and ch not in V:
            out[-1] += ch
        else:
            out.append(ch)
    return out


class Frankish:
    def __init__(self, db=DEFAULT_DB, register="full"):
        if register not in ("full", "plain"):
            raise FrankishError("register must be 'full' or 'plain'")
        self.register = register
        with open(os.path.join(DATA, "grammar.json"), encoding="utf-8") as f:
            self.g = json.load(f)
        for k in ("pronoun", "pronoun_preferred", "possessive_stem", "variants", "prep", "resume", "indefinite"):
            self.g[k] = {row[0]: row[1:] for row in self.g[k]}
        with open(os.path.join(DATA, "options.json"), encoding="utf-8") as f:
            opt = json.load(f)
        self.places = {p["name"]: p for p in opt["places"]}
        self.values = {v["option"]: v["values"] for v in opt["values"]}
        con = sqlite3.connect("file:%s?mode=ro" % os.path.abspath(db).replace("?", "%3f").replace("#", "%23"), uri=True)
        con.row_factory = sqlite3.Row
        self.words, self.by_head = {}, {}
        for r in con.execute("SELECT w.*, (SELECT english FROM translations t WHERE t.word_id=w.id "
                             "ORDER BY t.id LIMIT 1) AS english FROM words w ORDER BY w.id"):
            w = {k: ("" if r[k] is None else str(r[k]).strip()) for k in r.keys()}
            w["id"] = int(r["id"])
            self.words[w["id"]] = w
            self.by_head.setdefault(w["headword"], []).append(w)
        rules = {r["id"]: r["description"] for r in con.execute("SELECT id, description FROM grammar_rules")}
        con.close()
        self.noun_classes = dict(self.g["noun"])
        self.noun_classes["m_C"] = {"strip": 0, "suf": self.rule_endings(rules[1]), "src": "grammar rule 1"}
        self.noun_classes["m_u"] = {"strip": 1, "suf": self.rule_endings(rules[2]), "src": "grammar rule 2"}

    def rule_endings(self, text):
        found = {c + "_" + n: ("" if e == "∅" else e)
                 for c, n, e in re.findall(r"(nom|gen|dat|acc)\.(sg|pl) -([^\s,.]+)", text)}
        return [found[s] for s in self.g["slots"]]

    # ---------------------------------------------------------------- lexicon
    def lookup(self, lemma, kinds):
        """lemma may be 'swerd', '#177', or 'en:sword'."""
        if lemma.startswith("#"):
            w = self.words.get(int(lemma[1:]))
            if w is None:
                raise FrankishError("no word with id " + lemma)
            return w
        if lemma.startswith("en:"):
            want = lemma[3:].lower()
            hits = [w for w in self.words.values() if w["pos"] in kinds and want in self.senses(w)]
            if len(hits) != 1:
                raise FrankishError("'%s' has %d matches: %s" % (lemma, len(hits), ", ".join(
                    "%s #%d" % (w["headword"], w["id"]) for w in hits) or "none"))
            return hits[0]
        if lemma not in self.by_head:       # the lexicon writes long vowels with a macron
            lemma = lemma.translate(str.maketrans("âêîôû", "āēīōū"))
        hits = [w for w in self.by_head.get(lemma, []) if w["pos"] in kinds]
        if not hits:
            raise FrankishError("'%s' is not in the lexicon as %s" % (lemma, "/".join(kinds)))
        for w in hits:                      # homonyms: prefer one with a stored paradigm
            if w["gen_sg"] or w["pres_3sg"] or w["adj_masc_acc"]:
                return w
        return hits[0]

    @staticmethod
    def senses(w):
        return [re.sub(r"^to ", "", s.strip().lower()) for s in re.split(r"[,;/]", w["english"])]

    # ------------------------------------------------------------- morphology
    @staticmethod
    def cell(w, name):
        v = w.get(name, "")
        return [p.strip() for p in re.split(r"[,/]", v) if p.strip()] if v else []

    @staticmethod
    def noun_gender(w):
        g = "neut" if w["pos"] == "adjective" else w["gender_class"]
        if g in ("masc", "fem", "neut"):
            return g[0]
        last = w["headword"][-1]
        return "f" if last == "a" else "n" if last == "i" else "m"

    def derive_noun(self, w, slot):
        head, gen = w["headword"], self.noun_gender(w)
        key = gen + "_" + (head[-1] if head[-1] in V else "C")
        if re.search("[aei]u$", head):                      # dau, þeu, kniu: the u is stem, not ending
            key = gen + "_au"
        elif head[-1] == "ī":                               # haitī (field names must be ASCII for MATLAB)
            key = gen + "_ii"
        i = self.g["slots"].index(slot)
        c = self.noun_classes.get(key)
        if c is None:
            if slot in ("nom_sg", "acc_sg"):
                return head, "class unknown, bare form"
            raise FrankishError("no declension pattern recorded for '%s' (%s); cannot form %s" % (head, key, slot))
        stem, end = head[:len(head) - c["strip"]], c["suf"][i]
        if end and key.endswith("C") and re.search("[^%s][^%s][ae]r$" % (V, V), stem):      # hunger -> hungres
            stem = stem[:-2] + "r"
        return stem + end, "class " + key

    def derive_or_borrow(self, w, slot):
        for k in self.g["kin"]:                             # steupmōder declines like mōder
            if w["headword"] != k and w["headword"].endswith(k):
                got = self.cell(self.by_head[k][0], slot)
                if got:
                    return w["headword"][:-len(k)] + got[0], "like " + k
        return self.derive_noun(w, slot)

    def noun(self, w, case, num, after_article=False):
        slot = case + "_" + num
        if self.register == "plain" and after_article and slot == "dat_sg":
            slot = "acc_sg"
        got = self.cell(w, slot)
        if got:
            return self.tok(w, got[0], slot, "stored", got[1:])
        form, how = self.derive_or_borrow(w, slot)
        return self.tok(w, form, slot, "derived: " + how)

    @staticmethod
    def prefix_len(w):
        """Length of an unstressed prefix, read off the stress mark in the stored IPA."""
        ipa = w["ipa"].strip("/").replace("ˈ", "'")
        k = ipa.find("'")
        return len(ipa[:k].replace("ː", "")) if k > 0 else 0

    def verb_stems(self, w):
        inf, cls = w["headword"], w["gender_class"]
        if inf.endswith("ōn") or (inf.endswith("on") and "Weak" in cls):
            return "weak2", {"P": inf[:-2]}
        if inf.endswith("ēn"):
            return "weak3", {"P": inf[:-2]}
        m = re.match(r"^(.*?)(jan|ian|an|en)$", inf)
        if not m or cls in ("Irregular", "Preterite-Present"):
            raise FrankishError("'%s' has no stored paradigm and no pattern to derive one from" % inf)
        root, jan = m.group(1), m.group(2) in ("jan", "ian")
        if "Weak" in cls or (not cls and jan):
            if re.search("[%s]{2}[lmnrd]$|[āēīōūâêîôû][lmnrd]$" % V, root) or re.search("[^%s]d$" % V, root):
                past = root + "d"
            elif re.search("([%s]{2}|[āēīōūâêîôû])[sh]$" % V, root):
                past = root + "t"
            else:
                past = root + "id"
            return "weak1", {"P": root, "W": past}
        roman = re.match(r"^Class (I|II|III|IV|V|VI|VII) Strong$", cls)
        if not roman:
            raise FrankishError("'%s' has no conjugation class recorded; refusing to guess" % inf)
        k = roman.group(1)
        m = re.match("^(.*?)([%s]+)([^%s]*)$" % (V, V), root[self.prefix_len(w):])
        if not m:
            raise FrankishError("cannot find the root vowel of '%s'" % inf)
        on, v, co = root[:self.prefix_len(w)] + m.group(1), m.group(2), m.group(3)
        one = degem(co) if jan else co
        P, S, L, B, I = root, None, None, None, None
        if k == "I" and v in ("ī", "î"):
            I, S, L, B = root, on + "ai" + co, on + "i" + co, on + "i" + co
        elif k == "II" and v in ("eu", "iu", "io", "ū", "û"):
            I, S, L, B = on + ("iu" if v == "eu" else v) + co, on + "au" + co, on + "u" + co, on + "o" + co
        elif k == "III" and v in ("e", "i") and co:
            nasal = co[0] in "mn"
            I, L = on + "i" + co, on + "u" + co
            S, B = on + "a" + ("m" if co == "mm" else co), on + ("u" if nasal else "o") + co
        elif k in ("IV", "V") and v in ("e", "i") and co:
            I, S, L = on + "i" + one, on + "a" + one, on + "ā" + one
            B = on + ("o" if k == "IV" else "e") + one
        elif k == "VI" and v in ("a", "e") and co:
            I, S, L, B = on + "e" + one, on + "ō" + one, on + "ō" + one, on + "a" + one
        elif k == "VII" and v in ("a", "ā", "ai", "au", "ō"):
            past = on + ("ēu" if co in ("", "j") else ("eu" if v in ("au", "ō") else "ē") + degem(co))
            I, S, L, B = root, past, past, root
        if S is None:
            raise FrankishError("'%s' does not fit the ablaut pattern of %s" % (inf, cls))
        M = degem(I) if k in ("III", "IV", "V") else P
        return ("strong_j" if jan and k in ("V", "VI") else "strong"), {"P": P, "I": I, "S": S, "L": L, "B": B, "M": M}

    def derive_verb(self, w, slot):
        o = self.g["verb_override"].get(w["headword"], {})
        if slot in o:
            return o[slot], o["src"]
        table, stems = self.verb_stems(w)
        s, end = self.g["verb"][table][slot].split("+")
        form = stems[s] + end
        if slot == "past_part" and not self.prefix_len(w):
            form = "ga" + form
        return form, table + (" " + w["gender_class"] if table.startswith("strong") else "")

    def verb(self, w, slot):
        got = [w["headword"]] if slot == "infinitive" else self.cell(w, slot)
        prov, alts = "stored", got[1:]
        if got:
            form = got[0]
        else:
            form, how = self.derive_verb(w, slot)
            prov = "derived: " + how
        if slot == "pres_3sg" and ("Weak" in w["gender_class"] or "Strong" in w["gender_class"]) \
                and re.search("[%s][td]$" % V, form):
            alts = alts + [form[:-1] + ("d" if form[-1] == "t" else "t")]
        return self.tok(w, form, slot, prov, alts)

    def adjective(self, w, case, gen, num, weak=False, degree="", bare=False):
        """gen is m/f/n; bare = uninflected predicate or adverb."""
        head, prov = w["headword"], "stored"
        if degree:
            col = {"comp": "comparative", "sup": "superlative"}[degree]
            got = self.cell(w, col)
            base = got[0] if got else re.sub("[ioa]$", "", head) + {"comp": "iro", "sup": "isto"}[degree]
            prov = "stored" if got else "derived: " + col
            if bare or self.register == "plain":
                return self.tok(w, base, col, prov)
            return self.tok(w, re.sub("o$", "", base) + self.adj_ending("adj_weak", case, gen, num),
                            col, "derived: weak " + col)
        if bare or (weak and self.register == "plain"):
            return self.tok(w, head, "uninflected", "stored")
        g = {"m": "masc", "f": "fem", "n": "neut"}[gen] if num == "sg" else "pl"
        slot = "adj_%s_%s" % (g, case)
        stem = re.sub("[oa]$", "", head)
        if weak:
            return self.tok(w, re.sub("i$", "", stem) + self.adj_ending("adj_weak", case, gen, num),
                            slot, "derived: weak adjective")
        if self.register == "plain" and case == "dat" and num == "sg":
            return self.tok(w, re.sub("i$", "", stem) + "e", slot, "derived: plain-register dative")
        got = self.cell(w, slot)
        if got:
            return self.tok(w, got[0], slot, "stored", got[1:])
        if case in ("gen", "dat"):
            stem = re.sub("i$", "", stem)
        end = self.adj_ending("adj_strong", case, gen, num)
        return self.tok(w, stem + end if end else head, slot, "derived: strong adjective")

    def adj_ending(self, table, case, gen, num):
        return self.g[table][gen if num == "sg" else "pl"][CASES.index(case)]

    def article(self, case, gen, num):
        if self.register == "plain":
            head = "þat" if gen == "n" and num == "sg" and case in ("nom", "acc") else "þē"
            return self.tok(self.lookup(head, ["article"]), head, case + "_" + num, "plain register")
        w = self.lookup({"m": "þē", "f": "þiu", "n": "þat"}[gen], ["article"])
        return self.tok(w, self.cell(w, case + "_" + num)[0], case + "_" + num, "stored")

    def pronoun(self, code, case):
        head, num = self.g["pronoun"][code]
        w = self.lookup(head, ["pronoun"])
        slot = case + "_" + num
        got = self.cell(w, slot)
        form = self.g["pronoun_preferred"].get(code + "." + case, got)[0]
        alts = [x for x in got if x != form] + [x for x in self.g["variants"].get(form, []) if x not in got]
        return self.tok(w, form, slot, "stored", alts)

    def possessive(self, code, case, gen, num):
        stem = self.g["possessive_stem"][code][0]
        w = self.by_head[stem][0]
        if stem in self.g["possessive_invariable"] or self.register == "plain":
            return self.tok(w, stem, "possessive", "stored")
        end = self.g["possessive"][gen if num == "sg" else "pl"][CASES.index(case)]
        return self.tok(w, stem + end, "possessive", "stored" if not end else "derived: possessive")

    def plainword(self, lemma, kinds):
        w = self.lookup(lemma, kinds)
        return self.tok(w, w["headword"], "invariable", "stored")

    def tok(self, w, form, slot, prov, alts=None):
        return {"form": form, "lemma": w["headword"], "id": w["id"], "cell": slot, "source": prov,
                "alts": list(alts or []), "ipa": self.phonemic(form, w)}

    # ------------------------------------------------------------ noun phrase
    def np(self, x, case):
        """-> (tokens, person code, is_pronoun, is_wh)"""
        if isinstance(x, str):
            if x in self.g["pronoun"]:
                return [self.pronoun(x, case)], x, True, False
            x = {"n": x}
        if "and" in x:
            out = []
            for i, y in enumerate(aslist(x["and"])):
                if i:
                    out.append(self.plainword(x.get("conj", "endi"), ["conjunction"]))
                out += self.np(y, case)[0]
            return out, "3pl", False, False
        if "wh" in x:
            if case not in ("nom", "acc") or (x["wh"] == "hwē" and case != "nom"):
                raise FrankishError("the lexicon records no %s of '%s'" % (case, x["wh"]))
            return [self.plainword(x["wh"], ["pronoun"])], "3sg.n", False, True
        if "that" in x:                                    # þat 'that (thing)'
            w = self.lookup("þat", ["article"])
            slot = case + "_sg"
            return [self.tok(w, self.cell(w, slot)[0], slot, "stored")], "3sg.n", True, False
        case = x.get("casus", case)
        if x["n"] in self.g["indefinite"]:                  # niuwiht 'nothing', nain 'no one'
            kind, gen = self.g["indefinite"][x["n"]]
            extra = [k for k in x if k not in ("n", "casus", "rel") + (("adj",) if kind == "pronoun" else ())]
            if extra:
                raise FrankishError("'%s' stands alone; it cannot take %s%s" % (x["n"], ", ".join(extra),
                                    " (say nain gōd man, or nain with rel: nain, þe gōd ist)" if "adj" in extra else ""))
            w = self.lookup(x["n"], [kind])
            out = [self.noun(w, case, "sg") if kind == "pronoun" else self.adjective(w, case, gen, "sg")]
            for a in aslist(x.get("adj")):                  # niuwiht gōdes 'nothing (of) good'
                a = {"adj": a} if isinstance(a, str) else a
                if "adj" not in a or a.get("deg", "comp") != "comp":
                    raise FrankishError("'%s' takes only plain adjectives and comparatives" % x["n"])
                aw = self.lookup(a["adj"], ["adjective"])
                if "deg" in a:                              # niuwiht betires 'nothing better': strong here
                    base = self.adjective(aw, "nom", "m", "sg", degree="comp", bare=True)["form"]
                    out.append(self.tok(aw, re.sub("o$", "", base) + self.adj_ending("adj_strong", "gen", "n", "sg"),
                                        "comparative", "derived: strong comparative"))
                else:
                    out.append(self.adjective(aw, "gen", "n", "sg"))
            if "rel" in x:
                out += [","] + self.relative(x["rel"], gen, "sg") + [","]
            return out, "3sg." + gen, False, False
        try:
            w = self.lookup(x["n"], ["noun", "name"])
        except FrankishError as first:                      # þat dunkal 'the dark'
            try:
                w = self.lookup(x["n"], ["adjective"])
            except FrankishError:
                raise first from None
        num, gen = ("pl" if x.get("pl") else "sg"), self.noun_gender(w)
        out, wh, weak, art = [], False, False, False
        if x.get("neg"):
            out.append(self.plainword("ni", ["particle"]))
        det = x.get("det")
        if det == "def" and "gen" in x and not x.get("gen_post"):
            det = None                                      # þes fīandas urgōlī, not þea þes fīandas urgōlī
        if det in ("def", "that"):
            out.append(self.article(case, gen, num))
            weak = art = True
        elif det:
            d = self.lookup(det, ["determiner", "number"])
            out.append(self.adjective(d, case, gen, num))
            wh = det in ("hwelīk", "hweþar")
        poss = []
        if "poss" in x:
            poss = [self.possessive(x["poss"], case, gen, num)]
            if not x.get("poss_post"):
                out += poss
                poss = []
        owner = self.np(x["gen"], "gen")[0] if "gen" in x else []
        if not x.get("gen_post"):
            out += owner
            owner = []
        ncase = case
        if "num" in x:
            out.append(self.plainword(x["num"], ["number"]))
            num = "pl"
            if x["num"].endswith("tig") or x["num"] == "hund":
                ncase = "gen"                               # twenty *of* coins
        adjs = aslist(x.get("adj"))
        for i, a in enumerate(adjs):
            a = {"adj": a} if isinstance(a, str) else a
            if "part" in a:                                 # past participle as adjective
                pw = self.lookup(a["part"], ["verb"])
                p = self.verb(pw, "past_part")
                end = self.adj_ending("adj_weak" if weak else "adj_strong", case, gen, num)
                out.append(self.tok(pw, p["form"] + end, "past_part", p["source"]))
            else:
                out.append(self.adjective(self.lookup(a["adj"], ["adjective"]), case, gen, num,
                                          weak, a.get("deg", "")))
        out.append(self.noun(w, ncase, num, art))
        out += poss + owner
        for p in aslist(x.get("pp")):
            out += self.adverbial(p)[0]
        if "app" in x:
            out += [","] + self.np(x["app"], case)[0] + [","]
        if "rel" in x:
            out += [","] + self.relative(x["rel"], gen, num) + [","]
        return out, ("3pl" if num == "pl" else "3sg." + gen), False, wh

    def negative(self, x):
        """Is this subject, object or adverbial a negative word (nothing, no one, no X, never)?"""
        if isinstance(x, str):
            return x in self.g["negative"]
        return isinstance(x, dict) and (any(self.negative(x.get(k)) for k in ("n", "det", "adv", "np"))
                                        or any(self.negative(y) for y in aslist(x.get("and"))))

    def relative(self, c, gen, num):
        """The relativised slot is written as "rel" in the clause: {"subj":"rel", ...}."""
        neut = gen == "n" and num == "sg"
        w = self.lookup("þat" if neut else "þē", ["article"])
        lead = self.tok(w, "þat" if neut else "þe", "relative", "grammar rule 13")
        c = dict(c)
        subj = None
        if c.get("subj") == "rel":
            subj = "3pl" if num == "pl" else "3sg." + gen
            del c["subj"]
        else:
            for k in ("obj", "iobj"):
                if c.get(k) == "rel":
                    del c[k]
        return [lead] + self.clause(c, subordinate=True, silent_subj=subj)

    def adverbial(self, a):
        """-> (tokens, is_wh)"""
        if isinstance(a, str):
            a = {"adv": a}
        if "seq" in a:
            out = []
            for y in aslist(a["seq"]):
                out += self.adverbial(y)[0]
            return out, False
        if "wh" in a:
            return [self.plainword(a["wh"], ["adverb", "pronoun"])], True
        out = []
        if a.get("neg"):
            out.append(self.plainword("ni", ["particle"]))
        if "pre" in a:
            out.append(self.plainword(a["pre"], ["adverb"]))
        if "deg" in a:                                      # ēr -> ēris
            w = self.lookup(a["adv"], ["adverb", "adjective", "conjunction"])
            return out + [self.adjective(w, "nom", "m", "sg", degree=a["deg"], bare=True)], False
        if "adv" in a:
            return out + [self.plainword(a["adv"], ["adverb", "adjective", "preposition"])], False
        cases = self.g["prep"].get(a["prep"])
        if cases is None:
            raise FrankishError("no case government recorded for preposition '%s'" % a["prep"])
        out.append(self.plainword(a["prep"], ["preposition", "adverb"]))
        if "to" in a:                                       # compass word: fan norþ
            return out + [self.plainword(a["to"], ["adverb"])], False
        toks, _, _, wh = self.np(a["np"], cases[1 if a.get("dir") else 0])
        return out + toks, wh

    def predicate(self, p):
        if isinstance(p, dict) and "owner" in p:            # 'is Sigifriþ's'
            return self.np(p["owner"], "gen")[0], False
        if isinstance(p, str) or "adj" not in p or "n" in p:
            toks, _, _, wh = self.np(p, "nom")
            return toks, wh
        out = []
        for i, a in enumerate(aslist(p["adj"])):
            if i:
                out.append(self.plainword("endi", ["conjunction"]))
            out.append(self.adjective(self.lookup(a, ["adjective"]), "nom", "m", "sg",
                                      degree=p.get("deg", ""), bare=True))
        if "than" in p:
            out += [self.plainword("þan", ["conjunction"])] + self.np(p["than"], "nom")[0]
        return out, False

    # ----------------------------------------------------------------- clause
    def clause(self, c, subordinate=False, silent_subj=None, inherit=None, fronted=False, content=False):
        """One clause -> tokens. Rule 13: V2 in main clauses, verb-final in subordinate ones.
        content = the object of know, say, ask ...: opened by its question word, by oƀ
        'whether' if it is a question without one, and otherwise by þat. content is "open" when
        the main verb is negated: then 'whether' takes the subjunctive (ni weit oƀ ... sī)."""
        kind = c.get("type", "statement")
        parts, whs, persons = {}, [], silent_subj or inherit
        if kind == "command":
            persons = c.get("subj", "2sg")
            if persons not in ("2sg", "2pl"):
                raise FrankishError("a command is addressed to 2sg or 2pl")
        elif "subj" in c:
            toks, persons, pro, wh = self.np(c["subj"], "nom")
            parts["subj"] = toks
            if wh:
                whs.append("subj")
        elif persons is None:
            raise FrankishError("the intent has no subject")
        prons = []
        for k, case in (("obj", "acc"), ("iobj", "dat")):
            if k in c:
                toks, _, pro, wh = self.np(c[k], case)
                parts[k] = toks
                if pro:
                    prons.append(k)
                if wh:
                    whs.append(k)
        if "pred" in c:
            parts["pred"], wh = self.predicate(c["pred"])
            if wh:
                whs.append("pred")
        advs = []
        for i, a in enumerate(aslist(c.get("adv"))):
            parts["adv%d" % i], wh = self.adverbial(a)
            advs.append("adv%d" % i)
            if wh:
                whs.append("adv%d" % i)

        # verb complex
        if "verb" not in c:
            raise FrankishError("the intent has no verb")
        main = self.lookup(c["verb"], ["verb"])
        num = "pl" if "pl" in persons else "sg"
        pn = persons[0] + num
        if kind == "command":
            slot = "imp_" + num
        else:
            unsettled = content == "open" and kind == "question" and not whs and "mood" not in c
            mood = "sbjv_" if c.get("mood") == "sbjv" or kind == "wish" or unsettled else ""
            slot = {"pres": "pres_", "past": "past_"}[c.get("tense", "pres")] + mood + pn
        rest = []
        if "modal" in c:
            fin, rest = self.lookup(c["modal"], ["verb"]), [self.verb(main, "infinitive")]
        elif c.get("passive"):
            aux = c["passive"] if isinstance(c["passive"], str) else "wesan"
            fin, rest = self.lookup(aux, ["verb"]), [self.verb(main, "past_part")]
        else:
            fin = main
        neg = c.get("neg")
        if neg is None:                                     # negative concord: Ik ni sehu niuwiht
            neg = any(self.negative(x) for x in [c.get(k) for k in ("subj", "obj", "iobj", "pred")] + aslist(c.get("adv")))
        ni = [self.plainword("ni", ["particle"])] if neg else []
        finite = [] if c.get("gap") else ni + [self.verb(fin, slot)]
        aci = [self.verb(self.lookup(c["aci"], ["verb"]), "infinitive")] if "aci" in c else []

        # what stands first
        front = c.get("front")
        if content and whs:
            front = whs[0]
        elif subordinate or fronted or kind in ("command", "wish", "narrative"):
            front = "none"
        elif whs:
            front = whs[0]
        elif front is None:
            front = "none" if kind == "question" or "subj" not in c else "subj"
        if front not in ("none", "neg") and front not in parts:
            raise FrankishError("cannot front '%s': the clause has no such part" % front)
        if front == "neg" and not ni:
            raise FrankishError("front 'neg' needs neg:true")

        order = ["subj"] + prons
        full = [k for k in ("obj", "iobj") if k not in prons]
        tail = full + ["pred"] + advs
        pick = lambda ks: [t for k in ks if k != front and k in parts for t in parts[k]]
        if subordinate:
            out = []
            if content and whs:
                out = list(parts[front])
            elif content:
                out = [self.plainword("oƀ", ["conjunction"]) if kind == "question" else self.plainword("þat", ["article"])]
            out += pick(order + tail) + aci + rest + finite
        else:
            out = list(parts.get(front, []))
            if front == "none" and kind == "question" and c.get("polar"):
                out.append(self.plainword(c["polar"], ["determiner"]))
            out += finite + pick(order) + rest + pick(full) + aci + pick(["pred"] + advs)
        if "that" in c:                                     # content clause: no comma
            out += self.clause(c["that"], subordinate=True, content="open" if ni else "settled")
        return out

    def sentence(self, c, inherit=None):
        """Clause plus coordination, adjoined clauses and vocative -> tokens."""
        if "coord" in c:
            out, seen = [], inherit
            for i, d in enumerate(aslist(c["coord"])):
                if i:
                    conj = d.get("conj", "endi")
                    if conj in ("", "ok"):
                        out.append(",")
                    if conj:
                        out.append(self.plainword(conj, ["conjunction"]))
                if "type" not in d and "type" in c:
                    d = dict(d, type=c["type"])
                out += self.sentence(d, seen)
                if "subj" in d and d.get("type") != "command":
                    seen = self.np(d["subj"], "nom")[1]
            return out + self.vocative(c)
        out, before, after = [], [], []
        for s in aslist(c.get("sub")):
            toks = [self.plainword(s["conj"], ["conjunction", "adverb", "article"])] + self.clause(s, subordinate=True)
            if s.get("pos", "before") == "after":
                after += [","] + toks
            else:
                before += toks + [","]
                r = s.get("resume", self.g["resume"].get(s["conj"], [""])[0])
                if r:
                    before.append(self.plainword(r, ["conjunction", "adverb"]))
        return before + self.clause(c, inherit=inherit, fronted=bool(before)) + after + self.vocative(c)

    def vocative(self, c):
        return [","] + self.np(c["voc"], "nom")[0] if "voc" in c else []

    # -------------------------------------------------------------- phonology
    @staticmethod
    def g2p(us):
        out = []
        for i, u in enumerate(us):
            ch, nxt = u[0], (us[i + 1] if i + 1 < len(us) else "")
            prv = us[i - 1] if i else ""
            if ch in LONG:
                p = LONG[ch]
            elif ch == "g":
                p = "g" if len(u) > 1 or prv[-1:] == "n" else "ɣ"
            elif ch == "n" and nxt[:1] in ("g", "k") and nxt:
                p = "ŋ"
            elif ch == "h":
                p = "h" if i == 0 and nxt[:1] in V and nxt else "x"
            elif ch == "w" and prv == "h":
                p = "ʍ"
            else:
                p = CONS.get(ch, ch)
            out.append(p + "ː" if len(u) > 1 else p)
        return out

    @staticmethod
    def ipa_units(ipa):
        """-> (segments, index of the stressed syllable's first segment or -1)"""
        segs, stress = [], -1
        for ch in ipa.strip("/"):
            if ch in "'ˈ":
                stress = len(segs)
            elif ch == "ː" and segs:
                segs[-1] += ch
            elif ch != " ":
                segs.append(ch)
        return segs, stress

    def phonemic(self, form, w):
        """Phonemes of an inflected form; reuses the lexicon's own IPA for the shared stem."""
        form = form.lower()
        head = w["headword"].lower()
        if form.startswith("ga") and not head.startswith("ga") and len(form) > 4:
            segs, stress = self.phonemic(form[2:], w)
            return ["ɣ", "a"] + segs, (stress if stress >= 0 else 0) + 2
        us, hu = units(form), units(head)
        segs = self.g2p(us)
        known, stress = self.ipa_units(w["ipa"])
        if len(known) == len(hu):
            for i in range(min(len(us), len(hu))):
                if us[i] != hu[i]:
                    break
                segs[i] = known[i]
        return segs, min(stress, len(segs) - 1)

    @staticmethod
    def phonetic(segs):
        """Rules 9-12, 16, 19 and the medial voicing of þ, applied in feeding order."""
        s = list(segs)
        n = len(s)
        vowel = [x[0] in IPA_VOWELS for x in s]
        for i in range(n):                                       # rule 9: i-umlaut of u, o
            if s[i][0] in "uo" and not (i and s[i - 1] in ("a", "e", "i")):    # not in au, eu, iu
                j = i + 1
                while j < n and not vowel[j] and s[j] != "j":
                    j += 1
                if j < n and s[j][0] in "ij":
                    s[i] = {"u": "y", "o": "ø"}[s[i][0]] + s[i][1:]
        for i in range(1, n - 1):                                # rule 10 (b): þ voiced medially
            if s[i] == "θ" and s[i - 1][0] in VOICED and s[i + 1][0] in VOICED:
                s[i] = "ð"
        if n:                                                    # rule 10: final devoicing
            s[-1] = {"b": "p", "d": "t", "ɣ": "x"}.get(s[-1], s[-1])
        for i in range(n):
            nxt = s[i + 1] if i + 1 < n else ""
            if s[i] == "ɣ" and nxt[:1] == "i":                   # rule 11
                s[i] = "ʝ"
            elif s[i] == "f" and nxt == "t":                     # rule 12
                s[i] = "ɸ"
            elif s[i][0] == "x" and i and s[i - 1][0] in FRONT:  # rule 16
                s[i] = "ç" + s[i][1:]
        for i in range(1, n):                                    # rule 19
            if s[i] == "i" and s[i - 1] == "a":
                s[i] = "i̯"
        return s

    @staticmethod
    def show(segs, stress):
        return "".join(("ˈ" if i == stress else "") + x for i, x in enumerate(segs))

    # ---------------------------------------------------------- mistyped options
    def check(self, intent):
        """Refuse options the generator would otherwise ignore (data/options.json)."""
        bad = []
        for c in aslist(intent):
            self.check_clause(c, "sentence", bad)
        if bad:
            raise FrankishError("; ".join(bad))

    def check_keys(self, x, place, bad):
        here = self.places[place]
        for k, v in x.items():
            if k in here["options"]:
                if k in self.values and isinstance(v, str) and v not in self.values[k]:
                    bad.append('"%s" cannot be "%s" (choose from: %s)' % (k, v, ", ".join(self.values[k])))
                continue
            value = [o for o in self.values if k in self.values[o]]
            near = nearest(k, here["options"])
            other = [p["label"] for p in self.places.values() if k in p["options"]]
            if value:
                hint = 'did you mean "%s":"%s"?' % (value[0], k)
            elif other:
                hint = "it belongs in " + other[0]
            elif near:
                hint = 'did you mean "%s"?' % near
            else:
                far = [(p["label"], nearest(k, p["options"])) for p in self.places.values()]
                far = [f for f in far if f[1]]
                hint = 'did you mean "%s", in %s?' % (far[0][1], far[0][0]) if far else \
                    "choose from: " + ", ".join(here["options"])
            bad.append('unknown option "%s" in %s (%s)' % (k, here["label"], hint))

    def check_clause(self, c, place, bad):
        if not isinstance(c, dict):
            return
        if "coord" in c and place in ("sentence", "part"):
            self.check_keys(c, "coord", bad)
            for d in aslist(c["coord"]):
                self.check_clause(d, "part", bad)
        elif c.get("type") == "fragment" and place == "sentence":
            self.check_keys(c, "fragment", bad)
            self.check_np(c.get("np"), bad)
        else:
            self.check_keys(c, place, bad)
            for k in ("subj", "obj", "iobj"):
                self.check_np(c.get(k), bad)
            p = c.get("pred")
            if isinstance(p, dict) and "owner" in p:
                self.check_keys(p, "owner", bad)
                self.check_np(p["owner"], bad)
            elif isinstance(p, dict) and "adj" in p and "n" not in p:
                self.check_keys(p, "predadj", bad)
                self.check_np(p.get("than"), bad)
            else:
                self.check_np(p, bad)
            for a in aslist(c.get("adv")):
                self.check_adv(a, bad)
            self.check_clause(c.get("that"), "inner", bad)
            if "sub" in self.places[place]["options"]:
                for d in aslist(c.get("sub")):
                    self.check_clause(d, "sub", bad)
        self.check_np(c.get("voc"), bad)

    def check_np(self, x, bad):
        if not isinstance(x, dict):
            return
        if "and" in x:
            self.check_keys(x, "and", bad)
            for y in aslist(x["and"]):
                self.check_np(y, bad)
        elif "wh" in x or "that" in x:
            self.check_keys(x, "wh" if "wh" in x else "thatnoun", bad)
        else:
            self.check_keys(x, "noun", bad)
            self.check_np(x.get("gen"), bad)
            self.check_np(x.get("app"), bad)
            for a in aslist(x.get("adj")):
                if isinstance(a, dict):
                    self.check_keys(a, "adjective", bad)
            for a in aslist(x.get("pp")):
                self.check_adv(a, bad)
            self.check_clause(x.get("rel"), "inner", bad)

    def check_adv(self, a, bad):
        if not isinstance(a, dict):
            return
        if "seq" in a:
            self.check_keys(a, "seq", bad)
            for y in aslist(a["seq"]):
                self.check_adv(y, bad)
        elif "wh" in a:
            self.check_keys(a, "wh", bad)
        else:
            self.check_keys(a, "adverbial", bad)
            self.check_np(a.get("np"), bad)

    # -------------------------------------------------------------------- API
    def generate(self, intent):
        """intent: dict, or list of dicts for several sentences."""
        self.check(intent)
        result = {"frankish": "", "phonemic": "", "phonetic": "", "words": []}
        for c in aslist(intent):
            kind = c.get("type", "statement")
            if kind == "fragment":
                toks = self.np(c["np"], "nom")[0] + self.vocative(c)
            else:
                toks = self.sentence(c)
            end = c.get("punct", {"question": "?", "command": "!", "fragment": ""}.get(kind, "."))
            text = ""
            while toks and toks[-1] == ",":
                toks.pop()
            prev = ""
            words = []
            for t in toks:
                if t == ",":
                    text += "" if prev == "," else ","
                else:
                    text += (" " if text else "") + t["form"]
                    words.append(t)
                prev = t
            text = text[:1].upper() + text[1:] + end
            broad = " ".join(self.show(*t["ipa"]) for t in words)
            narrow = " ".join(self.show(self.phonetic(t["ipa"][0]), t["ipa"][1]) for t in words)
            sep = " " if result["frankish"] else ""
            result["frankish"] += sep + text
            result["phonemic"] += (" | " if sep else "") + broad
            result["phonetic"] += (" | " if sep else "") + narrow
            for t in words:
                result["words"].append({"form": t["form"], "lemma": t["lemma"], "id": t["id"],
                                        "cell": t["cell"], "source": t["source"], "alts": t["alts"]})
        return result

    def command(self, text):
        """One of sovereignty's decisions ('fetch sword', 'look left') -> what Siegfried says."""
        with open(os.path.join(DATA, "sovereign_commands.json"), encoding="utf-8") as f:
            for row in json.load(f):
                if row["command"] == text.strip():
                    return self.generate(row["intent"])
        raise FrankishError("'%s' is not in sovereignty's action space" % text)


def main():
    p = argparse.ArgumentParser(description="Generate a Frankish sentence from a semantic intent.")
    p.add_argument("intent", nargs="?", help="intent as JSON, or - for stdin")
    p.add_argument("--command", help="a sovereignty command, e.g. 'fetch sword'")
    p.add_argument("--register", choices=["full", "plain"], default="full")
    p.add_argument("--db", default=DEFAULT_DB)
    p.add_argument("--json", action="store_true", help="print the whole result, word sources included")
    a = p.parse_args()
    try:
        fr = Frankish(a.db, a.register)
        if a.command:
            r = fr.command(a.command)
        elif a.intent:
            r = fr.generate(json.loads(sys.stdin.read() if a.intent == "-" else a.intent))
        else:
            p.error("give an intent or --command")
    except FrankishError as e:
        sys.exit("cannot say this: %s" % e)
    except json.JSONDecodeError as e:
        sys.exit("the intent is not valid JSON: %s" % e)
    if a.json:
        print(json.dumps(r, ensure_ascii=False, indent=1))
    else:
        print(r["frankish"], "/" + r["phonemic"] + "/", "[" + r["phonetic"] + "]", sep="\n")


if __name__ == "__main__":
    main()
