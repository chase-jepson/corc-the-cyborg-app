import json, re, sys, collections
run = sys.argv[1]
ev = [json.loads(l) for l in open(run + "/events.jsonl") if "\"k\":\"start\"" not in l]
def esc(b):
    return b.decode('utf-8', 'replace').replace('\x1b', '\\e').replace('\x07', '\\a').replace('\r', '\\r').replace('\n', '\\n')
pats = {
  '?2031h': rb'\x1b\[\?[0-9;]*2031[0-9;]*h', '?2031l': rb'\x1b\[\?[0-9;]*2031[0-9;]*l',
  'OSC10?': rb'\x1b\]10;\?', 'OSC11?': rb'\x1b\]11;\?', 'DA1': rb'\x1b\[0?c', 'XTVERSION': rb'\x1b\[>0?q',
  'CPR 6n': rb'\x1b\[6n', '?996n': rb'\x1b\[\?996n', '16t': rb'\x1b\[16t', '?1004h': rb'\x1b\[\?[0-9;]*1004[0-9;]*h',
  'altscreen': rb'\x1b\[\?1049h',
}
print('== timeline (out = child→terminal, ans = terminal answer, inj = probe)')
switch_t = None
phase = 'A'
sgr = collections.defaultdict(collections.Counter)
for e in ev:
    b = bytes.fromhex(e['h'])
    t = e['t']
    if e['k'] == 'out':
        for name, p in pats.items():
            for m in re.finditer(p, b):
                print(f"{t:8.3f} out  {name:10s} {esc(m.group(0))}")
        for m in re.finditer(rb'\x1b\[([0-9;:]*)m', b):
            parts = m.group(1).split(b';')
            for i in range(len(parts) - 4):
                if parts[i] == b'38' and parts[i+1] == b'2':
                    sgr[phase][tuple(int(x) for x in parts[i+2:i+5])] += 1
    elif e['k'] == 'ans':
        print(f"{t:8.3f} ans  {esc(b)}")
    elif e['k'] == 'inj':
        print(f"{t:8.3f} inj  {e['n']:14s} {esc(b)[:60]}")
    elif e['k'] == 'switch':
        print(f"{t:8.3f} switch → {e['n']}"); phase = 'B'
    else:
        print(f"{t:8.3f} {e['k']} {e['n']}")
for ph in sgr:
    top = sgr[ph].most_common(8)
    print(f"== phase {ph} top truecolor fg: " + ', '.join(f"rgb{c}×{n}" for c, n in top))
