function tf = frk_starts(s, head)
% FRK_STARTS  Does s begin with head? (startsWith came in R2016b)
tf = strncmp(s, head, numel(head));
end
