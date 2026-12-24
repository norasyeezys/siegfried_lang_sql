# Frankish generator

Semantic intent in, Ripuarian Frankish sentence + phonemic + phonetic IPA out. Deterministic.
Two native implementations (Python 3.9+, MATLAB R2025a with Database Toolbox) share the tables in `data/`.
`siegfried_lang.sqlite` is only ever opened read-only.

    python3 -I python/frankish.py '{"verb":"sehan","subj":"1sg","obj":{"n":"swerd","det":"def"}}'
    python3 -I python/frankish.py --command "fetch sword"        # add --json for word sources

    fr = FrankishGenerator();  r = fr.generate('{"verb":"sehan","subj":"1sg","obj":"swerd"}');
    r = fr.command('fetch sword');

## Intent

| key | value |
|---|---|
| `verb` | infinitive (required) |
| `subj` `obj` `iobj` | noun phrase |
| `pred` | noun phrase, `{"adj":"gōd"}`, `{"adj":"hard","deg":"comp","than":NP}`, or `{"owner":NP}` |
| `type` | `statement` (default) `question` `command` `wish` `narrative` (verb-first) `fragment` (uses `np`) |
| `tense` `mood` | `pres`/`past`; `sbjv` |
| `modal` `passive` `neg` `aci` | `"willjan"`; `true`; `true`; infinitive after see/hear/let |
| `adv` | list of adverbs, `{"prep":"in","np":NP,"dir":true}` (`dir` = motion), `{"wh":"hwār"}` |
| `front` | what comes first: `obj` `iobj` `pred` `adv0` `adv1` `neg` |
| `sub` | adjoined clause: another intent plus `conj` (`oƀ þan ēr hwanda sō þat`), `pos:"after"` |
| `that` | content clause: "I know that ..."; with a question word in it, "I know where / who / what ..."; with `"type":"question"`, "whether ..." (`oƀ`); after a negated verb "whether" takes the subjunctive (`ni weit oƀ ... sī`) unless `"mood":"ind"` |
| `coord` | list of clauses; leave out `subj` to share it; `conj` sets the joiner |
| `voc` `punct` | person addressed; closing punctuation |

A noun phrase is a lemma (`"swerd"`, `"#177"`, `"en:dragon"`), a person (`"1sg"`, `"3sg.f"`, `"3pl"`),
`{"and":[NP,NP]}`, `{"wh":"hwat"}`, or `{"n":...}` with any of `pl det poss gen adj num rel app casus`.
In `rel`, the shared noun is written `"rel"`: `{"n":"hring","rel":{"verb":"geƀan","subj":"kuning","obj":"rel"}}`.

## Behaviour to know about

- A stored paradigm cell always wins. Otherwise the form is derived by class, and the word's `source` says so.
- With no stored genitive, a-stems take `-as` (Bergakker), read from grammar rule 1 for masculines and from `n_C` in `data/grammar.json` for neuters.
- Unknown or misplaced options, and wrong values of `type tense mood deg casus pos`, are refused with a suggestion.
  The allowed ones are in `data/options.json`, read by both versions: add an option there when you add one to the code.
- `niuwiht` (nothing), `iowiht` (anything), `nain` (no one) and `jegilīk` (everyone) can be a subject or object on their own: `"obj":"niuwiht"`.
  An adjective after `niuwiht` or `iowiht` goes in the genitive: `{"n":"niuwiht","adj":["gōd"]}` is `niuwiht gōdes`; with
  `{"adj":"gōd","deg":"comp"}` it is `niuwiht betires` (strong, as decided 2026-12-24; comparatives are weak elsewhere).
  "No one good" is `nain gōd man`, or `nain` with `rel`: `nain, þe gōd ist`.
- Negative words (`niuwiht`, `nain`, `nio`) keep `ni` before the verb: `Ik ni sehu niuwiht`. `"neg":false` leaves it out.
- What the lexicon cannot support raises an error (`FrankishError`, `Frankish:cannot`) rather than a guess.
- `register`: `full` uses the stored article and adjective paradigms (`þiu`, `þemō`); `plain` follows the older, levelled style of
  sentences 161-195 (`þē` nearly everywhere, endingless dative after it). Their articles were given full case forms on 2026-12-24.
- Weak adjective endings after the article are common Germanic, not something `grammar_rules` states.

## Tests

    python3 -I python/validate.py       # corpus, hidden paradigms, IPA, coverage
    python3 -I python/make_parity.py    # then, in matlab/:  validate_frankish

## In sovereignty

`sovereignty_v3/siegfried_sovereign_mind.py` loads `python/frankish.py` at start and speaks the lines in
`data/sovereign_commands.json`. Changing either changes what he says at the next start.
