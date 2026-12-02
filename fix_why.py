f = 'lib/ftp/ftp_server.dart'
lines = open(f, encoding='utf-8', newline='').read().split('\n')
# find the broken return (starts at 'return e.toString().replaceAll("') and ends at the line holding '", " ");'
i = next(k for k, l in enumerate(lines) if 'return e.toString().replaceAll("' in l)
j = i
while 'replaceAll("", " ");' not in lines[j]:
    j += 1
lines[i:j + 1] = ["    return e.toString().split(RegExp(r'\\s+')).join(' ');"]
open(f, 'w', encoding='utf-8', newline='').write('\n'.join(lines))
