function s = frk_join(c, sep)
% FRK_JOIN  Strings of a cell array with sep between them (strjoin came in R2013a).
s = '';
for i = 1:numel(c)
    if i > 1, s = [s sep]; end %#ok<AGROW>
    s = [s c{i}]; %#ok<AGROW>
end
end
