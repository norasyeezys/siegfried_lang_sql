function rows = frk_sqlite(file, table)
% FRK_SQLITE  All rows of one table of an SQLite 3 file, read-only, as a struct array.
%   rows = frk_sqlite('siegfried_lang.sqlite', 'words')
%   Every value is text ('' for NULL). Plain MATLAB, no toolbox and no driver: it reads
%   the file format itself (https://www.sqlite.org/fileformat2.html): ordinary tables
%   in a UTF-8 database, in rowid order. It never writes.
f = fopen(file, 'r');
if f < 0, error('Frankish:file', 'cannot open %s', file); end
B = double(fread(f, Inf, '*uint8')'); fclose(f);
if numel(B) < 100 || ~strcmp(char(B(1:15)), 'SQLite format 3'), error('Frankish:file', '%s is not an SQLite 3 database', file); end
if B(60) ~= 1, error('Frankish:file', '%s is not stored as UTF-8', file); end
wal = dir([file '-wal']);
if ~isempty(wal) && wal(1).bytes > 0
    error('Frankish:file', '%s has changes waiting in its -wal file: close the program that has it open', file);
end
psize = B(17)*256 + B(18); if psize == 1, psize = 65536; end
usable = psize - B(21);

master = walk(1);                                % type, name, tbl_name, rootpage, sql
root = 0;
for i = 1:size(master, 1)
    if strcmp(master{i,2}{1}, 'table') && strcmp(master{i,2}{2}, table)
        root = str2double(master{i,2}{4}); sql = master{i,2}{5};
    end
end
if root == 0, error('Frankish:file', 'no table %s in %s', table, file); end
[names, key] = columns(sql);
found = walk(root); n = numel(names);
vals = cell(size(found, 1), n); vals(:) = {''};
for i = 1:size(found, 1)
    v = found{i,2}; m = min(n, numel(v));        % a column added later is absent from old rows
    vals(i, 1:m) = v(1:m);
    if key, vals{i, key} = sprintf('%d', found{i,1}); end    % INTEGER PRIMARY KEY is the rowid
end
rows = cell2struct(vals, names, 2);

    function out = walk(page)
        % the leaves of a table b-tree, left to right: {rowid, values}
        base = (page - 1)*psize; h = base; if page == 1, h = h + 100; end
        kind = B(h+1); count = B(h+4)*256 + B(h+5);
        if kind == 13, ptr = h + 8; elseif kind == 5, ptr = h + 12;
        else error('Frankish:file', '%s: page %d is not part of an ordinary table', file, page); end
        out = cell(0, 2); parts = cell(count + 1, 1);
        for c = 1:count
            at = base + B(ptr + 2*c - 1)*256 + B(ptr + 2*c);
            if kind == 5
                parts{c} = walk(big(at, 4));
            else
                [len, at] = varint(at); [id, at] = varint(at);
                parts{c} = {id, record(payload(at, len))};
            end
        end
        if kind == 5, parts{count + 1} = walk(big(h + 8, 4)); else parts{count + 1} = cell(0, 2); end
        if ~isempty(parts), out = vertcat(parts{:}); end
    end

    function p = payload(at, len)
        % the bytes of one record, following its overflow pages
        most = usable - 35;
        if len <= most, p = B(at+1:at+len); return, end
        least = floor((usable - 12)*32/255) - 23;
        here = least + mod(len - least, usable - 4); if here > most, here = least; end
        p = zeros(1, len); p(1:here) = B(at+1:at+here); have = here;
        page = big(at + here, 4);
        while have < len
            b = (page - 1)*psize; take = min(len - have, usable - 4);
            p(have+1:have+take) = B(b+5:b+4+take); have = have + take;
            page = big(b, 4);
        end
    end

    function x = big(at, k)
        x = 0;
        for j = 1:k, x = x*256 + B(at + j); end
    end

    function [x, at] = varint(at)
        [x, at] = vint(B, at);
    end
end

function v = record(p)
% one record -> its values as text
[hlen, at] = vint(p, 0);
types = zeros(1, hlen); k = 0;
while at < hlen, k = k + 1; [types(k), at] = vint(p, at); end
v = cell(1, k); sizes = [0 1 2 3 4 6 8 8 0 0];
for i = 1:k
    t = types(i);
    if t >= 12, n = floor((t - 12)/2); else n = sizes(t + 1); end
    b = p(at+1:at+n); at = at + n;
    if t == 0
        v{i} = '';
    elseif t >= 12
        if n == 0, v{i} = '';
        elseif any(b > 127), v{i} = native2unicode(uint8(b), 'UTF-8');
        else v{i} = char(b); end
    elseif t >= 8
        v{i} = sprintf('%d', t - 8);
    elseif t == 7
        v{i} = sprintf('%.15g', hex2num(sprintf('%02x', b)));
    else
        x = 0; for j = 1:n, x = x*256 + b(j); end
        if b(1) > 127, x = x - 256^n; end
        v{i} = sprintf('%d', x);
    end
end
end

function [x, at] = vint(b, at)
% SQLite's variable-length integer, starting after position at
x = 0;
for j = 1:9
    at = at + 1; c = b(at);
    if j == 9, x = x*256 + c; return, end
    x = x*128 + mod(c, 128);
    if c < 128, return, end
end
end

function [names, key] = columns(sql)
% column names from CREATE TABLE, and which one is the INTEGER PRIMARY KEY (0: none)
sql = regexprep(sql, '--[^\n]*', '');
sql = regexprep(sql, '\s+', ' ');
a = find(sql == '(', 1); depth = 0; from = a + 1; names = {}; key = 0;
for i = a:numel(sql)
    if sql(i) == '(', depth = depth + 1; end
    if sql(i) == ')', depth = depth - 1; end
    if (sql(i) == ',' && depth == 1) || (sql(i) == ')' && depth == 0)
        d = strtrim(sql(from:i-1)); from = i + 1;
        w = regexp(d, '^["`\[]?(\w+)', 'tokens', 'once');
        if ~isempty(w) && ~any(strcmpi(w{1}, {'primary','foreign','unique','check','constraint'}))
            names{end+1} = w{1}; %#ok<AGROW>
            if ~isempty(regexpi(d, '^\S+ integer primary key', 'once')), key = numel(names); end
        end
        if depth == 0, break, end
    end
end
end
