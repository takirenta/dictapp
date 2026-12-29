#!/usr/bin/env python3
"""Validate reading-based reverse lookup: context kana -> FTS heading lookup -> kanji candidates."""
import sqlite3, glob, os, re, json, sys

BASE = os.path.expanduser('~/Library/Application Support/Quirel/ft')
DBS = glob.glob(BASE + '/*.sqlite')
ctxs = json.load(open('/tmp/dj_ctx.json'))
sample = [tuple(x) for x in json.load(open('/tmp/dj_sample.json'))]
truth = {str(c): t for c, t in sample}

KANA_RUN = re.compile(r'[ぁ-んァ-ヴー・]{2,}')
KANJI = re.compile(r'[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF]')

def kata2hira(s):
    return ''.join(chr(ord(c) - 0x60) if 'ァ' <= c <= 'ヶ' else c for c in s)

def hira2kata(s):
    return ''.join(chr(ord(c) + 0x60) if 'ぁ' <= c <= 'ゖ' else c for c in s)

def readings_for(code, ctx):
    i = ctx.find('▲')
    if i < 0:
        return []
    out = []
    for m in KANA_RUN.finditer(ctx):
        s, e = m.start(), m.end()
        if s <= i < e:  # reading overlapping placeholder itself
            continue
        dist = min(abs(s - i), abs(e - i))
        if dist > 14:
            continue
        r = m.group(0).strip('・ー')
        if len(r) < 2: continue
        out.append((dist, r))
    out.sort()
    seen = set(); res = []
    for _, r in out:
        if r in seen: continue
        seen.add(r); res.append(r)
    return res[:3]

header_cache = {}
def search_heading(reading):
    key = reading
    if key in header_cache: return header_cache[key]
    variants = {reading, hira2kata(reading), kata2hira(reading)}
    cand = set(); titles_hit = []
    for db in DBS:
        con = sqlite3.connect(db)
        try:
            cur = con.cursor()
            cur.execute("select title from meta limit 1"); title = cur.fetchone()[0]
            for v in variants:
                q = 'heading : "%s"' % v.replace('"', '')
                try:
                    cur.execute("SELECT heading FROM entries WHERE entries MATCH ? LIMIT 12", (q,))
                except Exception:
                    continue
                for (h,) in cur.fetchall():
                    if '[[G:' in h:
                        h_clean = re.sub(r'\[\[G:\d+:\d+\]\]', '', h)
                    else:
                        h_clean = h
                    for run in KANJI.findall(h_clean):
                        pass
                    ks = KANJI.findall(h_clean)
                    for k in ks:
                        cand.add(k)
                    if ks: titles_hit.append((title, h))
        finally:
            con.close()
    header_cache[key] = (cand, titles_hit)
    return header_cache[key]

results = {}
for code, t in sample:
    ctx = ctxs.get(str(code), '').replace('[[G:1:%s]]' % code, '▲')
    rs = readings_for(code, ctx)
    found = False; cands = set(); used = []
    for r in rs:
        c, th = search_heading(r)
        cands |= c; used.append((r, len(c), len(th)))
        if t in c: found = True
    results[str(code)] = {'truth': t, 'readings': rs, 'ncand': len(cands), 'found': found}
    print(code, 'truth', t, 'readings', rs, 'cands', len(cands), 'OK' if found else '')
ok = sum(1 for v in results.values() if v['found'])
print('reading-lookup hit', ok, '/30')
json.dump({k: v for k, v in results.items()}, open('/tmp/reading_check.json', 'w'), ensure_ascii=False)
