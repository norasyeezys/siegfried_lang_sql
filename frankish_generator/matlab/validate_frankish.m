function ok = validate_frankish()
% VALIDATE_FRANKISH  Replay python's answers (results/parity.json) in MATLAB and score the corpus.
%   Run python/make_parity.py first. Writes results/validation_matlab.txt.
here = fileparts(mfilename('fullpath')); addpath(here);
res = fullfile(here, '..', 'results');
rows = jsondecode(fileread(fullfile(res, 'parity.json'), 'Encoding', 'UTF-8'));
gen = struct('full', FrankishGenerator('register','full'), 'plain', FrankishGenerator('register','plain'));
con = sqlite(fullfile(here, '..', '..', 'siegfried_lang.sqlite'), 'readonly');
t = fetch(con, 'SELECT id, frankish FROM sentences'); close(con);
gold = containers.Map(double(t.id), cellstr(t.frankish));

out = fopen(fullfile(res, 'validation_matlab.txt'), 'w', 'n', 'UTF-8');
bad = 0; refused = 0; same = struct('full', 0, 'plain', 0); ncorpus = 0;
for i = 1:numel(rows)
    r = rows(i);
    got = struct('frankish','', 'phonemic','', 'phonetic','', 'words','', 'sources','', 'error','');
    try
        a = gen.(r.register).generate(r.intent);
        got.frankish = a.frankish; got.phonemic = a.phonemic; got.phonetic = a.phonetic;
        got.words = strjoin(cellfun(@(w) sprintf('%s|%d|%s|%s', w.form, w.id, w.cell, strjoin(w.alts, '/')), a.words, 'UniformOutput', false), ' ');
        got.sources = strjoin(cellfun(@(w) w.source, a.words, 'UniformOutput', false), ';');
    catch e
        if ~strcmp(e.identifier, 'Frankish:cannot'), fprintf('%s: %s\n', r.name, e.getReport()); end
        got.error = e.message; refused = refused + 1;
    end
    for f = fieldnames(got)'
        if ~strcmp(got.(f{1}), char(r.(f{1})))
            bad = bad + 1;
            fprintf(out, 'DIFFERS %s (%s) %s\n  python: %s\n  matlab: %s\n', r.name, r.register, f{1}, r.(f{1}), got.(f{1}));
            break
        end
    end
    if startsWith(r.name, 'corpus ')
        ncorpus = ncorpus + 0.5;
        same.(r.register) = same.(r.register) + strcmp(got.frankish, gold(sscanf(r.name, 'corpus %d')));
    end
end
msg = sprintf(['MATLAB vs Python: %d of %d cases agree in every field (%d of them refusals)\n' ...
    'Corpus, character for character: full %d/%d, plain %d/%d\n'], ...
    numel(rows) - bad, numel(rows), refused, same.full, ncorpus, same.plain, ncorpus);
fprintf(out, '%s', msg); fclose(out); fprintf('%s', msg);
ok = bad == 0;
end
