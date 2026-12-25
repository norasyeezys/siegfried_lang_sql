classdef FrankishGenerator < handle
    % FRANKISHGENERATOR  Semantic intent -> 5th-c. Ripuarian Frankish + IPA.
    %
    %   fr = FrankishGenerator();                        % or ('register','plain')
    %   r  = fr.generate('{"verb":"sehan","subj":"1sg","obj":"swerd"}');
    %   r.frankish, r.phonemic, r.phonetic, r.words
    %   r  = fr.command('fetch sword');                  % sovereignty's commands
    %
    % Native twin of python/frankish.py; both read data/grammar.json. An intent is a
    % JSON string or the struct frk_json makes of it. Impossible intents raise
    % 'Frankish:cannot'. The database is opened read-only.
    %
    % Runs in R2012b and later, without toolboxes. The source is plain ASCII, because old
    % versions read it in the computer's own encoding; letters beyond it are char(code):
    %   254 thorn (th)   257 275 299 333 363 = a e i o u with macron (long)
    %   226 234 238 244 251 = a e i o u with circumflex   384 b with stroke
    %   IPA: 720 long  712 stress  952 theta  946 beta  240 eth  611 gamma  331 ng

    properties (SetAccess = private)
        g               % grammar tables
        register
        words           % struct array, one per lexicon entry
        byHead          % headword -> indices into words
        byId            % id -> index
        nounClasses     % containers.Map
        dataDir
        places          % data/options.json: which options may stand where
        values          %   ... and which values some of them take
    end

    properties (Constant, Hidden)
        V = ['a' char([257 226]) 'e' char([275 234 235]) 'i' char([299 238]) 'o' char([333 244]) 'u' char([363 251])]
        CASES = {'nom','gen','dat','acc'}
        IPAV = ['aeiou' char([603 596]) 'y' char([248 593])]
        VOICED = ['aeiou' char([603 596]) 'y' char([248 593]) 'bdg' char([611 946 240]) 'mn' char(331) 'lrwj' char(669)]
        FRONT = ['ie' char(603) 'y' char(248)]
    end

    methods
        function o = FrankishGenerator(varargin)
            here = fileparts(mfilename('fullpath'));
            o.dataDir = fullfile(here, '..', 'data');
            p = inputParser;
            p.addParamValue('register', 'full');
            p.addParamValue('db', fullfile(here, '..', '..', 'siegfried_lang.sqlite'));
            p.parse(varargin{:});
            o.register = char(p.Results.register);
            if ~ismember(o.register, {'full','plain'})
                o.fail('register must be ''full'' or ''plain''');
            end
            o.g = frk_json(frk_read(fullfile(o.dataDir, 'grammar.json')));
            for k = {'pronoun','pronoun_preferred','possessive_stem','variants','prep','resume','indefinite'}
                m = containers.Map('KeyType','char','ValueType','any');
                for row = o.g.(k{1})(:)'
                    m(row{1}{1}) = row{1}(2:end);
                end
                o.g.(k{1}) = m;
            end
            opt = frk_json(frk_read(fullfile(o.dataDir, 'options.json')));
            o.places = opt.places; o.values = opt.values;
            o.load(char(p.Results.db));
        end

        function r = generate(o, intent)
            if ~isstruct(intent) && ~iscell(intent)
                intent = frk_json(char(intent));
            end
            o.check(intent);
            r = struct('frankish','', 'phonemic','', 'phonetic','', 'words',{{}});
            for c = o.aslist(intent)
                c = c{1}; %#ok<FXSET>
                kind = o.get(c, 'type', 'statement');
                if strcmp(kind, 'fragment')
                    toks = [o.np(c.np, 'nom'), o.vocative(c)];
                else
                    toks = o.sentence(c, '');
                end
                switch kind
                    case 'question', stop = '?';
                    case 'command',  stop = '!';
                    case 'fragment', stop = '';
                    otherwise,       stop = '.';
                end
                stop = o.get(c, 'punct', stop);
                while ~isempty(toks) && o.iscomma(toks{end}), toks(end) = []; end
                text = ''; broad = {}; narrow = {}; wasComma = false;
                for t = toks
                    t = t{1}; %#ok<FXSET>
                    if o.iscomma(t)
                        if ~wasComma, text = [text ',']; end %#ok<AGROW>
                        wasComma = true;
                        continue
                    end
                    if ~isempty(text), text = [text ' ']; end %#ok<AGROW>
                    text = [text t.form]; %#ok<AGROW>
                    wasComma = false;
                    broad{end+1} = o.show(t.segs, t.stress); %#ok<AGROW>
                    narrow{end+1} = o.show(o.phonetic(t.segs), t.stress); %#ok<AGROW>
                    r.words{end+1} = rmfield(t, {'segs','stress'});
                end
                if ~isempty(text), text(1) = o.capital(text(1)); end
                text = [text stop]; %#ok<AGROW>
                if isempty(r.frankish)
                    s1 = ''; s2 = '';
                else
                    s1 = ' '; s2 = ' | ';
                end
                r.frankish = [r.frankish s1 text];
                r.phonemic = [r.phonemic s2 frk_join(broad, ' ')];
                r.phonetic = [r.phonetic s2 frk_join(narrow, ' ')];
            end
        end

        function r = command(o, text)
            % One of sovereignty's decisions -> what Siegfried says.
            rows = o.aslist(frk_json(frk_read(fullfile(o.dataDir, 'sovereign_commands.json'))));
            for row = rows
                if strcmp(row{1}.command, strtrim(char(text)))
                    r = o.generate(row{1}.intent);
                    return
                end
            end
            o.fail('''%s'' is not in sovereignty''s action space', char(text));
        end

        % --------------------------------------------------- mistyped options
        function check(o, intent)
            % Refuse options the generator would otherwise ignore.
            bad = {};
            for c = o.aslist(intent), bad = [bad o.checkClause(c{1}, 'sentence')]; end %#ok<AGROW>
            if ~isempty(bad), o.fail('%s', frk_join(bad, '; ')); end
        end

        function bad = checkKeys(o, x, place)
            here = o.places(strcmp({o.places.name}, place)); bad = {};
            for k = fieldnames(x)'
                k = k{1}; v = x.(k); %#ok<FXSET>
                if ismember(k, here.options)
                    i = find(strcmp({o.values.option}, k), 1);
                    if ~isempty(i) && ischar(v) && ~ismember(v, o.values(i).values)
                        bad{end+1} = sprintf('"%s" cannot be "%s" (choose from: %s)', k, v, frk_join(o.values(i).values', ', ')); %#ok<AGROW>
                    end
                    continue
                end
                value = find(arrayfun(@(q) ismember(k, q.values), o.values), 1);
                near = o.nearest(k, here.options);
                other = find(arrayfun(@(q) ismember(k, q.options), o.places), 1);
                if ~isempty(value)
                    hint = sprintf('did you mean "%s":"%s"?', o.values(value).option, k);
                elseif ~isempty(other)
                    hint = ['it belongs in ' o.places(other).label];
                elseif ~isempty(near)
                    hint = sprintf('did you mean "%s"?', near);
                else
                    hint = ['choose from: ' frk_join(here.options', ', ')];
                    for q = o.places(:)'
                        near = o.nearest(k, q.options);
                        if ~isempty(near), hint = sprintf('did you mean "%s", in %s?', near, q.label); break, end
                    end
                end
                bad{end+1} = sprintf('unknown option "%s" in %s (%s)', k, here.label, hint); %#ok<AGROW>
            end
        end

        function bad = checkClause(o, c, place)
            bad = {};
            if ~isstruct(c), return, end
            if isfield(c, 'coord') && ismember(place, {'sentence','part'})
                bad = o.checkKeys(c, 'coord');
                for d = o.aslist(c.coord), bad = [bad o.checkClause(d{1}, 'part')]; end %#ok<AGROW>
            elseif strcmp(o.get(c, 'type', ''), 'fragment') && strcmp(place, 'sentence')
                bad = [o.checkKeys(c, 'fragment') o.checkNp(o.get(c, 'np', ''))];
            else
                bad = o.checkKeys(c, place);
                for k = {'subj','obj','iobj'}, bad = [bad o.checkNp(o.get(c, k{1}, ''))]; end %#ok<AGROW>
                p = o.get(c, 'pred', '');
                if isstruct(p) && isfield(p, 'owner')
                    bad = [bad o.checkKeys(p, 'owner') o.checkNp(p.owner)];
                elseif isstruct(p) && isfield(p, 'adj') && ~isfield(p, 'n')
                    bad = [bad o.checkKeys(p, 'predadj') o.checkNp(o.get(p, 'than', ''))];
                else
                    bad = [bad o.checkNp(p)];
                end
                for a = o.aslist(o.get(c, 'adv', [])), bad = [bad o.checkAdv(a{1})]; end %#ok<AGROW>
                bad = [bad o.checkClause(o.get(c, 'that', ''), 'inner')];
                if ismember('sub', o.places(strcmp({o.places.name}, place)).options)
                    for d = o.aslist(o.get(c, 'sub', [])), bad = [bad o.checkClause(d{1}, 'sub')]; end %#ok<AGROW>
                end
            end
            bad = [bad o.checkNp(o.get(c, 'voc', ''))];
        end

        function bad = checkNp(o, x)
            bad = {};
            if ~isstruct(x), return, end
            if isfield(x, 'and')
                bad = o.checkKeys(x, 'and');
                for y = o.aslist(x.and), bad = [bad o.checkNp(y{1})]; end %#ok<AGROW>
            elseif isfield(x, 'wh')
                bad = o.checkKeys(x, 'wh');
            elseif isfield(x, 'that')
                bad = o.checkKeys(x, 'thatnoun');
            else
                bad = [o.checkKeys(x, 'noun') o.checkNp(o.get(x, 'gen', '')) o.checkNp(o.get(x, 'app', ''))];
                for a = o.aslist(o.get(x, 'adj', []))
                    if isstruct(a{1}), bad = [bad o.checkKeys(a{1}, 'adjective')]; end %#ok<AGROW>
                end
                for a = o.aslist(o.get(x, 'pp', [])), bad = [bad o.checkAdv(a{1})]; end %#ok<AGROW>
                bad = [bad o.checkClause(o.get(x, 'rel', ''), 'inner')];
            end
        end

        function bad = checkAdv(o, a)
            bad = {};
            if ~isstruct(a), return, end
            if isfield(a, 'seq')
                bad = o.checkKeys(a, 'seq');
                for y = o.aslist(a.seq), bad = [bad o.checkAdv(y{1})]; end %#ok<AGROW>
            elseif isfield(a, 'wh')
                bad = o.checkKeys(a, 'wh');
            else
                bad = [o.checkKeys(a, 'adverbial') o.checkNp(o.get(a, 'np', ''))];
            end
        end

        % --------------------------------------------------------- morphology
        function [form, how] = deriveNoun(o, w, slot)
            head = w.headword; gen = o.nounGender(w);
            if any(head(end) == o.V), key = [gen '_' head(end)]; else, key = [gen '_C']; end
            if ~isempty(regexp(head, '[aei]u$', 'once')), key = [gen '_au']; end   % dau, kniu: the u is stem, not ending
            if head(end) == char(299), key = [gen '_ii']; end      % haiti with long final i
            if ~isKey(o.nounClasses, key)
                if ismember(slot, {'nom_sg','acc_sg'})
                    form = head; how = 'class unknown, bare form';
                    return
                end
                o.fail('no declension pattern recorded for ''%s'' (%s); cannot form %s', head, key, slot);
            end
            c = o.nounClasses(key);
            stem = head(1:end - c.strip);
            suf = c.suf{strcmp(o.g.slots, slot)};
            if ~isempty(suf) && key(end) == 'C' && ...
                    ~isempty(regexp(stem, ['[^' o.V '][^' o.V '][ae]r$'], 'once'))   % hunger -> hungres
                stem = [stem(1:end-2) 'r'];
            end
            form = [stem suf]; how = ['class ' key];
        end

        function [form, how] = deriveVerb(o, w, slot)
            if isfield(o.g.verb_override, w.headword) && isfield(o.g.verb_override.(w.headword), slot)
                form = o.g.verb_override.(w.headword).(slot);
                how = o.g.verb_override.(w.headword).src;
                return
            end
            [tbl, stems] = o.verbStems(w);
            parts = regexp(o.g.verb.(tbl).(slot), '\+', 'split');
            form = [stems.(parts{1}) parts{2}];
            if strcmp(slot, 'past_part') && o.prefixLen(w) == 0
                form = ['ga' form];
            end
            how = tbl;
            if frk_starts(tbl, 'strong'), how = [tbl ' ' w.gender_class]; end
        end

        function got = cell(~, w, name)
            got = {};
            if isfield(w, name) && ~isempty(w.(name))
                got = strtrim(regexp(w.(name), '[,/]', 'split'));
                got = got(~cellfun(@isempty, got));
            end
        end
    end

    methods (Access = private)
        % ------------------------------------------------------------ loading
        function load(o, db)
            o.words = frk_sqlite(db, 'words');
            tr = frk_sqlite(db, 'translations');             % in id order: the first meaning counts
            [o.words.english] = deal('');
            first = containers.Map('KeyType','char','ValueType','any');
            for i = 1:numel(tr)
                if ~isKey(first, tr(i).word_id), first(tr(i).word_id) = tr(i).english; end
            end
            names = fieldnames(o.words); vals = strtrim(struct2cell(o.words));
            for i = 1:numel(o.words)
                if isKey(first, o.words(i).id), vals{end, i} = strtrim(first(o.words(i).id)); end
            end
            o.words = cell2struct(vals, names, 1);
            o.byHead = containers.Map('KeyType','char','ValueType','any');
            o.byId = containers.Map('KeyType','double','ValueType','double');
            for i = 1:numel(o.words)
                o.words(i).id = str2double(o.words(i).id);
                h = o.words(i).headword;
                if isKey(o.byHead, h), o.byHead(h) = [o.byHead(h) i]; else, o.byHead(h) = i; end
                o.byId(o.words(i).id) = i;
            end
            rules = frk_sqlite(db, 'grammar_rules'); rid = {rules.id};
            o.nounClasses = containers.Map('KeyType','char','ValueType','any');
            for f = fieldnames(o.g.noun)'
                o.nounClasses(f{1}) = o.g.noun.(f{1});
            end
            o.nounClasses('m_C') = struct('strip', 0, 'suf', {o.ruleEndings(rules(strcmp(rid, '1')).description)}, 'src', 'grammar rule 1');
            o.nounClasses('m_u') = struct('strip', 1, 'suf', {o.ruleEndings(rules(strcmp(rid, '2')).description)}, 'src', 'grammar rule 2');
        end

        function suf = ruleEndings(o, text)
            m = regexp(text, '(nom|gen|dat|acc)\.(sg|pl) -([^\s,.]+)', 'tokens');
            suf = cell(numel(o.g.slots), 1); %#ok<CPROPLC>
            for t = m
                e = t{1}{3};
                if strcmp(e, char(8709)), e = ''; end
                suf{strcmp(o.g.slots, [t{1}{1} '_' t{1}{2}])} = e;
            end
        end

        % ------------------------------------------------------------ lexicon
        function w = lookup(o, lemma, kinds)
            if frk_starts(lemma, '#')
                id = str2double(lemma(2:end));
                if isnan(id) || ~isKey(o.byId, id), o.fail('no word with id %s', lemma); end
                w = o.words(o.byId(id));
                return
            end
            if frk_starts(lemma, 'en:')
                want = lower(lemma(4:end));
                hit = [];
                for i = find(ismember({o.words.pos}, kinds))
                    s = regexprep(strtrim(lower(regexp(o.words(i).english, '[,;/]', 'split'))), '^to ', '');
                    if any(strcmp(strtrim(s), want)), hit(end+1) = i; end %#ok<AGROW>
                end
                if numel(hit) ~= 1
                    list = arrayfun(@(i) sprintf('%s #%d', o.words(i).headword, o.words(i).id), hit, 'UniformOutput', false);
                    if isempty(list), list = {'none'}; end
                    o.fail('''%s'' has %d matches: %s', lemma, numel(hit), frk_join(list, ', '));
                end
                w = o.words(hit);
                return
            end
            hit = [];
            if ~isKey(o.byHead, lemma)      % the lexicon writes long vowels with a macron
                from = char([226 234 238 244 251]); to = char([257 275 299 333 363]);
                for i = 1:5, lemma(lemma == from(i)) = to(i); end
            end
            if isKey(o.byHead, lemma)
                hit = o.byHead(lemma);
                hit = hit(ismember({o.words(hit).pos}, kinds));
            end
            if isempty(hit), o.fail('''%s'' is not in the lexicon as %s', lemma, frk_join(kinds, '/')); end
            for i = hit                     % homonyms: prefer one with a stored paradigm
                w = o.words(i);
                if ~isempty(w.gen_sg) || ~isempty(w.pres_3sg) || ~isempty(w.adj_masc_acc), return, end
            end
            w = o.words(hit(1));
        end

        function gen = nounGender(~, w)
            c = w.gender_class;
            if strcmp(w.pos, 'adjective'), c = 'neut'; end
            if ismember(c, {'masc','fem','neut'})
                gen = c(1);
            elseif w.headword(end) == 'a'
                gen = 'f';
            elseif w.headword(end) == 'i'
                gen = 'n';
            else
                gen = 'm';
            end
        end

        function n = prefixLen(~, w)
            ipa = strrep(regexprep(w.ipa, '^/+|/+$', ''), char(712), '''');
            k = find(ipa == '''', 1);
            if isempty(k) || k == 1, n = 0; else, n = numel(strrep(ipa(1:k-1), char(720), '')); end
        end

        function t = noun(o, w, casus, num, afterArticle)
            slot = [casus '_' num];
            if strcmp(o.register, 'plain') && afterArticle && strcmp(slot, 'dat_sg'), slot = 'acc_sg'; end
            got = o.cell(w, slot);
            if ~isempty(got)
                t = o.tok(w, got{1}, slot, 'stored', got(2:end));
                return
            end
            for k = o.g.kin(:)'              % steupmoder declines like moder
                if ~strcmp(w.headword, k{1}) && frk_ends(w.headword, k{1})
                    ix = o.byHead(k{1});
                    got = o.cell(o.words(ix(1)), slot);
                    if ~isempty(got)
                        t = o.tok(w, [w.headword(1:end-numel(k{1})) got{1}], slot, ['derived: like ' k{1}], {});
                        return
                    end
                end
            end
            [form, how] = o.deriveNoun(w, slot);
            t = o.tok(w, form, slot, ['derived: ' how], {});
        end

        function [tbl, s] = verbStems(o, w)
            inf = w.headword; cls = w.gender_class; v0 = o.V;
            if frk_ends(inf, [char(333) 'n']) || (frk_ends(inf, 'on') && ~isempty(strfind(cls, 'Weak')))
                tbl = 'weak2'; s = struct('P', inf(1:end-2)); return
            end
            if frk_ends(inf, [char(275) 'n'])
                tbl = 'weak3'; s = struct('P', inf(1:end-2)); return
            end
            m = regexp(inf, '^(.*?)(jan|ian|an|en)$', 'tokens', 'once');
            if isempty(m) || ismember(cls, {'Irregular','Preterite-Present'})
                o.fail('''%s'' has no stored paradigm and no pattern to derive one from', inf);
            end
            root = m{1}; jan = ismember(m{2}, {'jan','ian'});
            if ~isempty(strfind(cls, 'Weak')) || (isempty(cls) && jan)
                hit = @(p) ~isempty(regexp(root, p, 'once'));
                if hit(['[' v0 [']{2}[lmnrd]$|[' char([257 275 299 333 363 226 234 238 244 251]) '][lmnrd]$']]) || hit(['[^' v0 ']d$'])
                    past = [root 'd'];
                elseif hit(['([' v0 [']{2}|[' char([257 275 299 333 363 226 234 238 244 251]) '])[sh]$']])
                    past = [root 't'];
                else
                    past = [root 'id'];
                end
                tbl = 'weak1'; s = struct('P', root, 'W', past); return
            end
            k = regexp(cls, '^Class (III|II|IV|I|VII|VI|V) Strong$', 'tokens', 'once');
            if isempty(k), o.fail('''%s'' has no conjugation class recorded; refusing to guess', inf); end
            k = k{1}; n = o.prefixLen(w);
            m = regexp(root(n+1:end), ['^(.*?)([' v0 ']+)([^' v0 ']*)$'], 'tokens', 'once');
            if isempty(m), o.fail('cannot find the root vowel of ''%s''', inf); end
            on = [root(1:n) m{1}]; v = m{2}; co = m{3};
            one = co; if jan, one = o.degem(co); end
            P = root; S = []; L = []; B = []; I = [];
            if strcmp(k,'I') && ismember(v, {char(299),char(238)})
                I = root; S = [on 'ai' co]; L = [on 'i' co]; B = L;
            elseif strcmp(k,'II') && ismember(v, {'eu','iu','io',char(363),char(251)})
                iv = v; if strcmp(v,'eu'), iv = 'iu'; end
                I = [on iv co]; S = [on 'au' co]; L = [on 'u' co]; B = [on 'o' co];
            elseif strcmp(k,'III') && ismember(v, {'e','i'}) && ~isempty(co)
                I = [on 'i' co]; L = [on 'u' co];
                if strcmp(co,'mm'), S = [on 'am']; else, S = [on 'a' co]; end
                if any(co(1) == 'mn'), B = [on 'u' co]; else, B = [on 'o' co]; end
            elseif ismember(k, {'IV','V'}) && ismember(v, {'e','i'}) && ~isempty(co)
                I = [on 'i' one]; S = [on 'a' one]; L = [on char(257) one];
                if strcmp(k,'IV'), B = [on 'o' one]; else, B = [on 'e' one]; end
            elseif strcmp(k,'VI') && ismember(v, {'a','e'}) && ~isempty(co)
                I = [on 'e' one]; S = [on char(333) one]; L = S; B = [on 'a' one];
            elseif strcmp(k,'VII') && ismember(v, {'a',char(257),'ai','au',char(333)})
                if isempty(co) || strcmp(co,'j')
                    S = [on [char(275) 'u']];
                elseif ismember(v, {'au',char(333)})
                    S = [on 'eu' o.degem(co)];
                else
                    S = [on char(275) o.degem(co)];
                end
                I = root; L = S; B = root;
            end
            if isempty(S), o.fail('''%s'' does not fit the ablaut pattern of %s', inf, cls); end
            M = P; if ismember(k, {'III','IV','V'}), M = o.degem(I); end
            tbl = 'strong'; if jan && ismember(k, {'V','VI'}), tbl = 'strong_j'; end
            s = struct('P',P, 'I',I, 'S',S, 'L',L, 'B',B, 'M',M);
        end

        function t = verb(o, w, slot)
            if strcmp(slot, 'infinitive'), got = {w.headword}; else, got = o.cell(w, slot); end
            if ~isempty(got)
                form = got{1}; alts = got(2:end); prov = 'stored';
            else
                [form, how] = o.deriveVerb(w, slot);
                alts = {}; prov = ['derived: ' how];
            end
            if strcmp(slot, 'pres_3sg') && ~isempty(regexp(w.gender_class, 'Weak|Strong', 'once')) && ...
                    ~isempty(regexp(form, ['[' o.V '][td]$'], 'once'))
                if form(end) == 't', x = 'd'; else, x = 't'; end
                alts{end+1} = [form(1:end-1) x];
            end
            t = o.tok(w, form, slot, prov, alts);
        end

        function t = adjective(o, w, casus, gen, num, weak, degree, bare)
            head = w.headword; plain = strcmp(o.register, 'plain');
            if ~isempty(degree)
                if strcmp(degree, 'comp'), col = 'comparative'; suf = 'iro'; else, col = 'superlative'; suf = 'isto'; end
                got = o.cell(w, col);
                if ~isempty(got)
                    base = got{1}; prov = 'stored';
                else
                    base = [regexprep(head, '[ioa]$', '') suf]; prov = ['derived: ' col];
                end
                if bare || plain
                    t = o.tok(w, base, col, prov, {});
                else
                    t = o.tok(w, [regexprep(base, 'o$', '') o.ending('adj_weak', casus, gen, num)], col, ['derived: weak ' col], {});
                end
                return
            end
            if bare || (weak && plain)
                t = o.tok(w, head, 'uninflected', 'stored', {});
                return
            end
            gg = 'pl';
            if strcmp(num, 'sg')
                switch gen
                    case 'm', gg = 'masc';
                    case 'f', gg = 'fem';
                    case 'n', gg = 'neut';
                end
            end
            slot = ['adj_' gg '_' casus];
            stem = regexprep(head, '[oa]$', '');
            if weak
                t = o.tok(w, [regexprep(stem, 'i$', '') o.ending('adj_weak', casus, gen, num)], slot, 'derived: weak adjective', {});
                return
            end
            if plain && strcmp(casus, 'dat') && strcmp(num, 'sg')
                t = o.tok(w, [regexprep(stem, 'i$', '') 'e'], slot, 'derived: plain-register dative', {});
                return
            end
            got = o.cell(w, slot);
            if ~isempty(got)
                t = o.tok(w, got{1}, slot, 'stored', got(2:end));
                return
            end
            if ismember(casus, {'gen','dat'}), stem = regexprep(stem, 'i$', ''); end
            suf = o.ending('adj_strong', casus, gen, num);
            if isempty(suf), form = head; else, form = [stem suf]; end
            t = o.tok(w, form, slot, 'derived: strong adjective', {});
        end

        function e = ending(o, tbl, casus, gen, num)
            if ~strcmp(num, 'sg'), gen = 'pl'; end
            e = o.g.(tbl).(gen){strcmp(o.CASES, casus)};
        end

        function t = article(o, casus, gen, num)
            slot = [casus '_' num];
            if strcmp(o.register, 'plain')
                head = char([254 275]);
                if gen == 'n' && strcmp(num,'sg') && ismember(casus, {'nom','acc'}), head = [char(254) 'at']; end
                t = o.tok(o.lookup(head, {'article'}), head, slot, 'plain register', {});
                return
            end
            switch gen
                case 'm', head = char([254 275]);
                case 'f', head = [char(254) 'iu'];
                case 'n', head = [char(254) 'at'];
            end
            w = o.lookup(head, {'article'});
            got = o.cell(w, slot);
            t = o.tok(w, got{1}, slot, 'stored', {});
        end

        function t = pronoun(o, code, casus)
            hn = o.g.pronoun(code);
            w = o.lookup(hn{1}, {'pronoun'});
            slot = [casus '_' hn{2}];
            got = o.cell(w, slot);
            form = got{1};
            if isKey(o.g.pronoun_preferred, [code '.' casus])
                p = o.g.pronoun_preferred([code '.' casus]); form = p{1};
            end
            alts = got(~strcmp(got, form));
            if isKey(o.g.variants, form)
                for x = o.aslist(o.g.variants(form))
                    if ~ismember(x{1}, got), alts{end+1} = x{1}; end %#ok<AGROW>
                end
            end
            t = o.tok(w, form, slot, 'stored', alts);
        end

        function t = possessive(o, code, casus, gen, num)
            if ~isKey(o.g.possessive_stem, code), o.fail('unknown possessor ''%s''', code); end
            stem = o.g.possessive_stem(code); stem = stem{1};
            ix = o.byHead(stem); w = o.words(ix(1));
            if ismember(stem, o.g.possessive_invariable) || strcmp(o.register, 'plain')
                t = o.tok(w, stem, 'possessive', 'stored', {});
                return
            end
            suf = o.ending('possessive', casus, gen, num);
            if isempty(suf), prov = 'stored'; else, prov = 'derived: possessive'; end
            t = o.tok(w, [stem suf], 'possessive', prov, {});
        end

        function t = plainword(o, lemma, kinds)
            w = o.lookup(lemma, kinds);
            t = o.tok(w, w.headword, 'invariable', 'stored', {});
        end

        function t = tok(o, w, form, slot, prov, alts)
            [segs, stress] = o.phonemic(form, w);
            t = struct('form', form, 'lemma', w.headword, 'id', w.id, 'cell', slot, 'source', prov, ...
                'alts', {alts}, 'segs', {segs}, 'stress', stress);
        end

        % -------------------------------------------------------- noun phrase
        function [out, person, isPro, isWh] = np(o, x, casus)
            isPro = false; isWh = false; person = '3sg.n';
            if ischar(x)
                if isKey(o.g.pronoun, x)
                    out = {o.pronoun(x, casus)}; person = x; isPro = true;
                    return
                end
                x = struct('n', x);
            end
            if isfield(x, 'and')
                out = {}; list = o.aslist(x.and);
                for i = 1:numel(list)
                    if i > 1, out{end+1} = o.plainword(o.get(x, 'conj', 'endi'), {'conjunction'}); end %#ok<AGROW>
                    out = [out o.np(list{i}, casus)]; %#ok<AGROW>
                end
                person = '3pl';
                return
            end
            if isfield(x, 'wh')
                if ~ismember(casus, {'nom','acc'}) || (strcmp(x.wh, ['hw' char(275)]) && ~strcmp(casus, 'nom'))
                    o.fail('the lexicon records no %s of ''%s''', casus, x.wh);
                end
                out = {o.plainword(x.wh, {'pronoun'})}; isWh = true;
                return
            end
            if isfield(x, 'that')
                w = o.lookup([char(254) 'at'], {'article'}); slot = [casus '_sg']; got = o.cell(w, slot);
                out = {o.tok(w, got{1}, slot, 'stored', {})}; isPro = true;
                return
            end
            casus = o.get(x, 'casus', casus);
            if ~isfield(x, 'n'), o.fail('a noun phrase needs "n"'); end
            if isKey(o.g.indefinite, x.n)                  % niuwiht 'nothing', nain 'no one'
                p = o.g.indefinite(x.n); gen = p{2}; may = {'n','casus','rel'};
                if strcmp(p{1}, 'pronoun'), may{end+1} = 'adj'; end
                extra = setdiff(fieldnames(x)', may, 'stable');
                tip = ''; if ismember('adj', extra), tip = [' (say nain g' char(333) 'd man, or nain with rel: nain, ' char(254) 'e g' char(333) 'd ist)']; end
                if ~isempty(extra), o.fail('''%s'' stands alone; it cannot take %s%s', x.n, frk_join(extra, ', '), tip); end
                w = o.lookup(x.n, p(1));
                if strcmp(p{1}, 'pronoun'), out = {o.noun(w, casus, 'sg', false)};
                else, out = {o.adjective(w, casus, gen, 'sg', false, '', false)}; end
                for a = o.aslist(o.get(x, 'adj', []))      % niuwiht godes 'nothing (of) good'
                    a = a{1}; %#ok<FXSET>
                    if ischar(a), a = struct('adj', a); end %#ok<FXSET>
                    if ~isfield(a, 'adj') || ~strcmp(o.get(a, 'deg', 'comp'), 'comp'), o.fail('''%s'' takes only plain adjectives and comparatives', x.n); end
                    aw = o.lookup(a.adj, {'adjective'});
                    if isfield(a, 'deg')                  % niuwiht betires 'nothing better': strong here
                        t = o.adjective(aw, 'nom', 'm', 'sg', false, 'comp', true);
                        out{end+1} = o.tok(aw, [regexprep(t.form, 'o$', '') o.ending('adj_strong', 'gen', 'n', 'sg')], 'comparative', 'derived: strong comparative', {}); %#ok<AGROW>
                    else
                        out{end+1} = o.adjective(aw, 'gen', 'n', 'sg', false, '', false); %#ok<AGROW>
                    end
                end
                if isfield(x, 'rel'), out = [out {o.comma()} o.relative(x.rel, gen, 'sg') {o.comma()}]; end
                person = ['3sg.' gen];
                return
            end
            try
                w = o.lookup(x.n, {'noun','name'});
            catch first
                try
                    w = o.lookup(x.n, {'adjective'});   % that dunkal 'the dark'
                catch
                    rethrow(first);
                end
            end
            num = 'sg'; if o.flag(x, 'pl'), num = 'pl'; end
            gen = o.nounGender(w); out = {}; weak = false; art = false;
            if o.flag(x, 'neg'), out{end+1} = o.plainword('ni', {'particle'}); end
            det = o.get(x, 'det', '');
            if strcmp(det, 'def') && isfield(x, 'gen') && ~o.flag(x, 'gen_post'), det = ''; end   % the owner comes first: no article of its own
            if ismember(det, {'def','that'})
                out{end+1} = o.article(casus, gen, num); weak = true; art = true;
            elseif ~isempty(det)
                out{end+1} = o.adjective(o.lookup(det, {'determiner','number'}), casus, gen, num, false, '', false);
                isWh = ismember(det, {['hwel' char(299) 'k'],['hwe' char(254) 'ar']});
            end
            post = {};
            if isfield(x, 'poss')
                p = o.possessive(x.poss, casus, gen, num);
                if o.flag(x, 'poss_post'), post = {p}; else, out{end+1} = p; end
            end
            if isfield(x, 'gen')
                owner = o.np(x.gen, 'gen');
                if o.flag(x, 'gen_post'), post = [post owner]; else, out = [out owner]; end
            end
            ncase = casus;
            if isfield(x, 'num')
                out{end+1} = o.plainword(x.num, {'number'}); num = 'pl';
                if frk_ends(x.num, 'tig') || strcmp(x.num, 'hund'), ncase = 'gen'; end   % twenty *of* coins
            end
            for a = o.aslist(o.get(x, 'adj', []))
                a = a{1}; %#ok<FXSET>
                if ischar(a), a = struct('adj', a); end %#ok<FXSET>
                if isfield(a, 'part')
                    pw = o.lookup(a.part, {'verb'}); p = o.verb(pw, 'past_part');
                    tbl = 'adj_strong'; if weak, tbl = 'adj_weak'; end
                    out{end+1} = o.tok(pw, [p.form o.ending(tbl, casus, gen, num)], 'past_part', p.source, {}); %#ok<AGROW>
                else
                    out{end+1} = o.adjective(o.lookup(a.adj, {'adjective'}), casus, gen, num, weak, o.get(a, 'deg', ''), false); %#ok<AGROW>
                end
            end
            out = [out {o.noun(w, ncase, num, art)} post];
            for p = o.aslist(o.get(x, 'pp', [])), out = [out o.adverbial(p{1})]; end %#ok<AGROW>
            if isfield(x, 'app'), out = [out {o.comma()} o.np(x.app, casus) {o.comma()}]; end
            if isfield(x, 'rel'), out = [out {o.comma()} o.relative(x.rel, gen, num) {o.comma()}]; end
            if strcmp(num, 'pl'), person = '3pl'; else, person = ['3sg.' gen]; end
        end

        function tf = negative(o, x)
            % Is this subject, object or adverbial a negative word (nothing, no one, no X, never)?
            tf = false;
            if ischar(x)
                tf = ismember(x, o.g.negative);
            elseif isstruct(x)
                for k = {'n','det','adv','np'}, tf = tf || o.negative(o.get(x, k{1}, '')); end
                for y = o.aslist(o.get(x, 'and', [])), tf = tf || o.negative(y{1}); end
            end
        end

        function out = relative(o, c, gen, num)
            neut = gen == 'n' && strcmp(num, 'sg');
            if neut, head = [char(254) 'at']; form = [char(254) 'at']; else, head = char([254 275]); form = [char(254) 'e']; end
            lead = o.tok(o.lookup(head, {'article'}), form, 'relative', 'grammar rule 13', {});
            silent = '';
            if o.isrel(c, 'subj')
                if strcmp(num, 'pl'), silent = '3pl'; else, silent = ['3sg.' gen]; end
                c = rmfield(c, 'subj');
            else
                for k = {'obj','iobj'}
                    if o.isrel(c, k{1}), c = rmfield(c, k{1}); end
                end
            end
            out = [{lead} o.clause(c, true, silent, false)];
        end

        function [out, isWh] = adverbial(o, a)
            out = {}; isWh = false;
            if ischar(a), a = struct('adv', a); end
            if isfield(a, 'seq')
                for y = o.aslist(a.seq), out = [out o.adverbial(y{1})]; end %#ok<AGROW>
                return
            end
            if isfield(a, 'wh')
                out = {o.plainword(a.wh, {'adverb','pronoun'})}; isWh = true;
                return
            end
            if o.flag(a, 'neg'), out{end+1} = o.plainword('ni', {'particle'}); end
            if isfield(a, 'pre'), out{end+1} = o.plainword(a.pre, {'adverb'}); end
            if isfield(a, 'deg')
                w = o.lookup(a.adv, {'adverb','adjective','conjunction'});
                out{end+1} = o.adjective(w, 'nom', 'm', 'sg', false, a.deg, true);
                return
            end
            if isfield(a, 'adv')
                out{end+1} = o.plainword(a.adv, {'adverb','adjective','preposition'});
                return
            end
            if ~isKey(o.g.prep, a.prep), o.fail('no case government recorded for preposition ''%s''', a.prep); end
            cases = o.g.prep(a.prep);
            out{end+1} = o.plainword(a.prep, {'preposition','adverb'});
            if isfield(a, 'to')
                out{end+1} = o.plainword(a.to, {'adverb'});
                return
            end
            [toks, ~, ~, isWh] = o.np(a.np, cases{1 + o.flag(a, 'dir')});
            out = [out toks];
        end

        function [out, isWh] = predicate(o, p)
            isWh = false;
            if isstruct(p) && isfield(p, 'owner')
                out = o.np(p.owner, 'gen');
                return
            end
            if ischar(p) || ~isfield(p, 'adj') || isfield(p, 'n')
                [out, ~, ~, isWh] = o.np(p, 'nom');
                return
            end
            out = {}; list = o.aslist(p.adj);
            for i = 1:numel(list)
                if i > 1, out{end+1} = o.plainword('endi', {'conjunction'}); end %#ok<AGROW>
                out{end+1} = o.adjective(o.lookup(list{i}, {'adjective'}), 'nom', 'm', 'sg', false, o.get(p, 'deg', ''), true); %#ok<AGROW>
            end
            if isfield(p, 'than'), out = [out {o.plainword([char(254) 'an'], {'conjunction'})} o.np(p.than, 'nom')]; end
        end

        % ------------------------------------------------------------- clause
        function out = clause(o, c, subordinate, person, fronted, content)
            % Rule 13: V2 in main clauses, verb-final in subordinate ones.
            % content = the object of know, say, ask ...: opened by its question word, by ob
            % 'whether' if it is a question without one, and otherwise by that. content is 2 when
            % the main verb is negated: then 'whether' takes the subjunctive (ni weit ob ... si).
            if nargin < 6, content = 0; end
            kind = o.get(c, 'type', 'statement');
            parts = struct(); whs = {};
            if strcmp(kind, 'command')
                person = o.get(c, 'subj', '2sg');
                if ~ismember(person, {'2sg','2pl'}), o.fail('a command is addressed to 2sg or 2pl'); end
            elseif isfield(c, 'subj')
                [parts.subj, person, ~, wh] = o.np(c.subj, 'nom');
                if wh, whs{end+1} = 'subj'; end
            elseif isempty(person)
                o.fail('the intent has no subject');
            end
            prons = {}; full = {}; roles = {'obj','acc'; 'iobj','dat'};
            for i = 1:2
                k = roles{i,1};
                pro = false;
                if isfield(c, k)
                    [parts.(k), ~, pro, wh] = o.np(c.(k), roles{i,2});
                    if wh, whs{end+1} = k; end %#ok<AGROW>
                end
                if pro, prons{end+1} = k; else, full{end+1} = k; end %#ok<AGROW>
            end
            if isfield(c, 'pred')
                [parts.pred, wh] = o.predicate(c.pred);
                if wh, whs{end+1} = 'pred'; end
            end
            advs = {}; list = o.aslist(o.get(c, 'adv', []));
            for i = 1:numel(list)
                k = sprintf('adv%d', i - 1);         % adv0 is the first, as in the JSON
                [parts.(k), wh] = o.adverbial(list{i});
                advs{end+1} = k; %#ok<AGROW>
                if wh, whs{end+1} = k; end %#ok<AGROW>
            end

            if ~isfield(c, 'verb'), o.fail('the intent has no verb'); end
            main = o.lookup(c.verb, {'verb'});
            num = 'sg'; if ~isempty(strfind(person, 'pl')), num = 'pl'; end
            if strcmp(kind, 'command')
                slot = ['imp_' num];
            else
                mood = ''; if strcmp(o.get(c, 'mood', ''), 'sbjv') || strcmp(kind, 'wish') || ...
                        (content == 2 && strcmp(kind, 'question') && isempty(whs) && ~isfield(c, 'mood')), mood = 'sbjv_'; end
                slot = [o.get(c, 'tense', 'pres') '_' mood person(1) num];
            end
            rest = {}; fin = main;
            passive = o.get(c, 'passive', false);
            if isfield(c, 'modal')
                fin = o.lookup(c.modal, {'verb'}); rest = {o.verb(main, 'infinitive')};
            elseif ischar(passive) || passive
                aux = 'wesan'; if ischar(passive), aux = passive; end
                fin = o.lookup(aux, {'verb'}); rest = {o.verb(main, 'past_part')};
            end
            neg = o.flag(c, 'neg'); finite = {};
            if ~isfield(c, 'neg')                          % negative concord: Ik ni sehu niuwiht
                for k = {'subj','obj','iobj','pred'}, neg = neg || o.negative(o.get(c, k{1}, '')); end
                for a = list, neg = neg || o.negative(a{1}); end
            end
            if ~o.flag(c, 'gap')
                if neg, finite = {o.plainword('ni', {'particle'})}; end
                finite{end+1} = o.verb(fin, slot);
            end
            aci = {}; if isfield(c, 'aci'), aci = {o.verb(o.lookup(c.aci, {'verb'}), 'infinitive')}; end

            front = o.get(c, 'front', '');
            if content && ~isempty(whs)
                front = whs{1};
            elseif subordinate || fronted || ismember(kind, {'command','wish','narrative'})
                front = 'none';
            elseif ~isempty(whs)
                front = whs{1};
            elseif isempty(front)
                front = 'subj'; if strcmp(kind, 'question') || ~isfield(c, 'subj'), front = 'none'; end
            end
            if ~ismember(front, {'none','neg'}) && ~isfield(parts, front)
                o.fail('cannot front ''%s'': the clause has no such part', front);
            end
            if strcmp(front, 'neg') && ~neg, o.fail('front ''neg'' needs neg:true'); end

            if subordinate
                out = {};
                if content && ~isempty(whs)
                    out = parts.(front);
                elseif content && strcmp(kind, 'question')
                    out = {o.plainword(['o' char(384)], {'conjunction'})};
                elseif content
                    out = {o.plainword([char(254) 'at'], {'article'})};
                end
                out = [out pick([{'subj'} prons full {'pred'} advs]) aci rest finite];
            else
                out = {};
                if isfield(parts, front), out = parts.(front); end
                if strcmp(front, 'none') && strcmp(kind, 'question') && isfield(c, 'polar')
                    out{end+1} = o.plainword(c.polar, {'determiner'});
                end
                out = [out finite pick([{'subj'} prons]) rest pick(full) aci pick([{'pred'} advs])];
            end
            if isfield(c, 'that')
                out = [out o.clause(c.that, true, '', false, 1 + neg)];
            end

            function ts = pick(keys)
                ts = {};
                for q = keys
                    if ~strcmp(q{1}, front) && isfield(parts, q{1}), ts = [ts parts.(q{1})]; end %#ok<AGROW>
                end
            end
        end

        function out = sentence(o, c, inherit)
            if isfield(c, 'coord')
                out = {}; seen = inherit; list = o.aslist(c.coord);
                for i = 1:numel(list)
                    d = list{i};
                    if i > 1
                        conj = o.get(d, 'conj', 'endi');
                        if ismember(conj, {'','ok'}), out{end+1} = o.comma(); end %#ok<AGROW>
                        if ~isempty(conj), out{end+1} = o.plainword(conj, {'conjunction'}); end %#ok<AGROW>
                    end
                    if ~isfield(d, 'type') && isfield(c, 'type'), d.type = c.type; end
                    out = [out o.sentence(d, seen)]; %#ok<AGROW>
                    if isfield(d, 'subj') && ~strcmp(o.get(d, 'type', ''), 'command')
                        [~, seen] = o.np(d.subj, 'nom');
                    end
                end
                out = [out o.vocative(c)];
                return
            end
            before = {}; after = {};
            for s = o.aslist(o.get(c, 'sub', []))
                s = s{1}; %#ok<FXSET>
                toks = [{o.plainword(s.conj, {'conjunction','adverb','article'})} o.clause(s, true, '', false)];
                if strcmp(o.get(s, 'pos', 'before'), 'after')
                    after = [after {o.comma()} toks]; %#ok<AGROW>
                else
                    before = [before toks {o.comma()}]; %#ok<AGROW>
                    r = '';
                    if isKey(o.g.resume, s.conj), r = o.g.resume(s.conj); r = r{1}; end
                    r = o.get(s, 'resume', r);
                    if ~isempty(r), before{end+1} = o.plainword(r, {'conjunction','adverb'}); end %#ok<AGROW>
                end
            end
            out = [before o.clause(c, false, inherit, ~isempty(before)) after o.vocative(c)];
        end

        function out = vocative(o, c)
            out = {};
            if isfield(c, 'voc'), out = [{o.comma()} o.np(c.voc, 'nom')]; end
        end

        % ---------------------------------------------------------- phonology
        function [segs, stress] = phonemic(o, form, w)
            form = o.small(form); head = o.small(w.headword);
            if frk_starts(form, 'ga') && ~frk_starts(head, 'ga') && numel(form) > 4
                [segs, stress] = o.phonemic(form(3:end), w);
                segs = [{char(611),'a'} segs]; stress = max(stress, 1) + 2;
                return
            end
            us = o.units(form); hu = o.units(head);
            segs = o.g2p(us);
            [known, stress] = o.ipaUnits(w.ipa);
            if numel(known) == numel(hu)
                for i = 1:min(numel(us), numel(hu))
                    if ~strcmp(us{i}, hu{i}), break, end
                    segs{i} = known{i};
                end
            end
            stress = min(stress, numel(segs));
        end
    end

    methods (Static)
        function s = capital(s)
            % upper, also for the long vowels, which old versions leave alone
            s = upper(s); a = char([257 275 299 333 363]); b = char([256 274 298 332 362]);
            for i = 1:5, s(s == a(i)) = b(i); end
        end

        function s = small(s)
            s = lower(s); a = char([256 274 298 332 362]); b = char([257 275 299 333 363]);
            for i = 1:5, s(s == a(i)) = b(i); end
        end

        function out = units(word)
            out = {};
            for ch = word
                if ~isempty(out) && out{end}(end) == ch && ~any(ch == FrankishGenerator.V)
                    out{end}(end+1) = ch;
                else
                    out{end+1} = ch; %#ok<AGROW>
                end
            end
        end

        function out = g2p(us)
            from = [char([257 226 275 234 235 299 238 333 244 363 251 254 384 273]) 'z']; V = FrankishGenerator.V; %#ok<PROPLC>
            to = {['a' char(720)],['a' char(720)],['e' char(720)],['e' char(720)],['e' char(720)],['i' char(720)],['i' char(720)],['o' char(720)],char([596 720]),['u' char(720)],['u' char(720)],char(952),char(946),char(240),'ts'};
            n = numel(us); out = cell(1, n);
            for i = 1:n
                u = us{i}; ch = u(1); nxt = ' '; prv = ' ';
                if i < n, nxt = us{i+1}(1); end
                if i > 1, prv = us{i-1}(end); end
                k = find(from == ch, 1);
                if ~isempty(k)
                    p = to{k};
                elseif ch == 'g'
                    p = char(611); if numel(u) > 1 || prv == 'n', p = 'g'; end
                elseif ch == 'n' && any(nxt == 'gk')
                    p = char(331);
                elseif ch == 'h'
                    p = 'x'; if i == 1 && any(nxt == V), p = 'h'; end %#ok<PROPLC>
                elseif ch == 'w' && i > 1 && strcmp(us{i-1}, 'h')
                    p = char(653);
                else
                    p = ch;
                end
                if numel(u) > 1, p = [p char(720)]; end %#ok<AGROW>
                out{i} = p;
            end
        end

        function [segs, stress] = ipaUnits(ipa)
            segs = {}; stress = 0;                       % 0 = unstressed word
            for ch = regexprep(ipa, '^/+|/+$', '')
                if any(ch == ['''' char(712)])
                    stress = numel(segs) + 1;
                elseif ch == char(720) && ~isempty(segs)
                    segs{end}(end+1) = ch;
                elseif ch ~= ' '
                    segs{end+1} = ch; %#ok<AGROW>
                end
            end
        end

        function s = phonetic(segs)
            % Rules 9-12, 16, 19 and the medial voicing of th, applied in feeding order.
            IPAV = FrankishGenerator.IPAV; VOICED = FrankishGenerator.VOICED; FRONT = FrankishGenerator.FRONT; %#ok<PROPLC>
            s = segs; n = numel(s);
            vowel = cellfun(@(x) any(x(1) == IPAV), s); %#ok<PROPLC>
            for i = 1:n                                                  % rule 9
                if any(s{i}(1) == 'uo') && ~(i > 1 && ismember(s{i-1}, {'a','e','i'}))
                    j = i + 1;
                    while j <= n && ~vowel(j) && ~strcmp(s{j}, 'j'), j = j + 1; end
                    if j <= n && any(s{j}(1) == 'ij')
                        if s{i}(1) == 'u', s{i}(1) = 'y'; else, s{i}(1) = char(248); end
                    end
                end
            end
            for i = 2:n-1                                                % rule 10 (b)
                if strcmp(s{i}, char(952)) && any(s{i-1}(1) == VOICED) && any(s{i+1}(1) == VOICED), s{i} = char(240); end %#ok<PROPLC>
            end
            if n > 0                                                     % rule 10
                switch s{n}
                    case 'b', s{n} = 'p';
                    case 'd', s{n} = 't';
                    case char(611), s{n} = 'x';
                end
            end
            for i = 1:n
                nxt = ''; if i < n, nxt = s{i+1}; end
                if strcmp(s{i}, char(611)) && frk_starts(nxt, 'i')             % rule 11
                    s{i} = char(669);
                elseif strcmp(s{i}, 'f') && strcmp(nxt, 't')             % rule 12
                    s{i} = char(632);
                elseif s{i}(1) == 'x' && i > 1 && any(s{i-1}(1) == FRONT) % rule 16
                    s{i}(1) = char(231); %#ok<PROPLC>
                end
            end
            for i = 2:n                                                  % rule 19
                if strcmp(s{i}, 'i') && strcmp(s{i-1}, 'a'), s{i} = ['i' char(815)]; end
            end
        end

        function out = show(segs, stress)
            if stress > 0, segs{stress} = [char(712) segs{stress}]; end
            out = [segs{:}];
        end

        function best = nearest(name, options)
            % The option that was probably meant, or ''.
            name = lower(name); best = ''; options = options(:)';
            for q = options
                if (frk_starts(name, q{1}) || (numel(name) > 2 && frk_starts(q{1}, name))) && numel(q{1}) > numel(best), best = q{1}; end
            end
            if ~isempty(best), return, end
            d = cellfun(@(q) FrankishGenerator.edits(name, q), options);
            [m, i] = min(d);
            if m <= 1 + (numel(name) > 4) && m < numel(options{i}), best = options{i}; end
        end

        function d = edits(a, b)
            row = 0:numel(b); prev = [];                 % swapping two neighbours counts as one
            for i = 1:numel(a)
                old = prev; prev = row; row = i;
                for j = 1:numel(b)
                    row(j+1) = min([prev(j+1) + 1, row(j) + 1, prev(j) + (a(i) ~= b(j))]);
                    if i > 1 && j > 1 && a(i) == b(j-1) && b(j) == a(i-1), row(j+1) = min(row(j+1), old(j-1) + 1); end
                end
            end
            d = row(end);
        end

        function l = aslist(x)
            if iscell(x), l = reshape(x, 1, []);
            elseif isstruct(x), l = reshape(num2cell(x), 1, []);
            elseif isempty(x), l = {};
            else, l = {x};
            end
        end
    end

    methods (Static, Access = private)
        function fail(varargin)
            error('Frankish:cannot', varargin{:});
        end
        function v = get(s, name, default)
            if isfield(s, name), v = s.(name); else, v = default; end
        end
        function tf = flag(s, name)
            tf = isfield(s, name) && ~isempty(s.(name)) && logical(s.(name)(1));
        end
        function tf = isrel(c, k)
            tf = isfield(c, k) && ischar(c.(k)) && strcmp(c.(k), 'rel');
        end
        function s = degem(s)
            if numel(s) > 1 && s(end) == s(end-1), s = s(1:end-1); end
        end
        function t = comma()
            t = struct('form', ',');
        end
        function tf = iscomma(t)
            tf = strcmp(t.form, ',');
        end
    end
end
