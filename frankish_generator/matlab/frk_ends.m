function tf = frk_ends(s, tail)
% FRK_ENDS  Does s end with tail? (endsWith came in R2016b)
n = numel(tail);
tf = numel(s) >= n && strcmp(s(end-n+1:end), tail);
end
