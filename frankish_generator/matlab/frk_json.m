function v = frk_json(text)
% FRK_JSON  JSON text -> MATLAB values, in the shapes jsondecode gives (R2016b).
%   object -> struct; array of objects with the same fields -> struct column;
%   array of numbers or of true/false -> column; any other array -> cell column;
%   [] and null -> [].
[tok, gap] = regexp(text, '"(?:[^"\\]|\\.)*"|[\[\]{}:,]|-?\d[\d.eE+-]*|true|false|null', 'match', 'split');
gap = [gap{:}];
if any(~isspace(gap)), bad(['unexpected ' gap(find(~isspace(gap), 1))]); end
n = numel(tok); k = 1;
v = value();
if k <= n, bad(['unexpected ' tok{k}]); end

    function t = next()
        if k > n, bad('it ends too early'); end
        t = tok{k}; k = k + 1;
    end

    function expect(c)
        t = next();
        if ~strcmp(t, c), bad(sprintf('expected %s, found %s', c, t)); end
    end

    function x = value()
        t = next();
        switch t(1)
            case '{', x = object();
            case '[', x = array();
            case '"', x = str(t);
            case 't', x = true;
            case 'f', x = false;
            case 'n', x = [];
            otherwise
                x = str2double(t);
                if isnan(x), bad(['unexpected ' t]); end
        end
    end

    function x = object()
        x = struct();
        if k <= n && strcmp(tok{k}, '}'), k = k + 1; return, end
        while true
            t = next();
            if t(1) ~= '"', bad(['expected a name in quotes, found ' t]); end
            name = fieldname(str(t));
            expect(':');
            x.(name) = value();
            t = next();
            if strcmp(t, '}'), return, end
            if ~strcmp(t, ','), bad(['expected , or }, found ' t]); end
        end
    end

    function x = array()
        c = {};
        if k <= n && strcmp(tok{k}, ']'), k = k + 1; x = []; return, end
        while true
            c{end+1, 1} = value(); %#ok<AGROW>
            t = next();
            if strcmp(t, ']'), break, end
            if ~strcmp(t, ','), bad(['expected , or ], found ' t]); end
        end
        x = c;
        if all(cellfun(@(e) isnumeric(e) && numel(e) == 1, c)) || all(cellfun(@(e) islogical(e) && numel(e) == 1, c))
            x = vertcat(c{:});
        elseif all(cellfun(@(e) isstruct(e) && numel(e) == 1, c))
            f = fieldnames(c{1});
            if all(cellfun(@(e) isequal(fieldnames(e), f), c)), x = vertcat(c{:}); end
        end
    end
end

function s = str(t)
% a quoted token -> its characters
s = t(2:end-1);
if ~any(s == '\'), if isempty(s), s = ''; end, return, end
out = ''; i = 1; esc = 'nrtbf'; code = [10 13 9 8 12];
while i <= numel(s)
    if s(i) ~= '\', out(end+1) = s(i); i = i + 1; continue, end %#ok<AGROW>
    c = s(i+1); j = find(esc == c, 1); i = i + 2;
    if c == 'u'
        if i + 3 > numel(s) || any(~isstrprop(s(i:i+3), 'xdigit')), bad('\u needs four hex digits'); end
        out(end+1) = char(hex2dec(s(i:i+3))); i = i + 4; %#ok<AGROW>
    elseif ~isempty(j)
        out(end+1) = char(code(j)); %#ok<AGROW>
    else
        out(end+1) = c; %#ok<AGROW>
    end
end
s = out;
end

function name = fieldname(name)
% a name MATLAB accepts as a field
if isvarname(name), return, end
name = regexprep(name, '[^A-Za-z0-9_]', '_');
if isempty(name) || ~isletter(name(1)) || iskeyword(name), name = ['x' name]; end
end

function bad(why)
error('Frankish:json', 'this is not valid JSON: %s', why);
end
