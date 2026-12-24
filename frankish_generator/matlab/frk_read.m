function s = frk_read(file)
% FRK_READ  A whole UTF-8 text file as one row of characters.
f = fopen(file, 'r');
if f < 0, error('Frankish:file', 'cannot open %s', file); end
b = fread(f, Inf, '*uint8')'; fclose(f);
s = native2unicode(b, 'UTF-8');
end
