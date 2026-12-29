#!/usr/bin/env python3
"""Test 2-pass agreement scheme for VLM gaiji reading on known DAIJIRIN glyphs."""
import json, re, random, sys
from PIL import Image, ImageDraw, ImageFont
sys.path.insert(0, '/Users/bj/hermes-workspace/dictapp/scripts')
import vlm_call as V

GJ = json.load(open('/Users/bj/hermes-workspace/dictapp/app/Resources/GaijiTables.json'))
zmap = GJ['tables']['DAIJIRIN']['z']
random.seed(3)
items = [(int(k), v) for k, v in zmap.items() if len(v) == 1]
sample = random.sample(items, 30)
out = '/tmp/gd_dj'
font = ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 18)

def make_sheet(seq, scale, cols, cell, path, seed):
    rnd = random.Random(seed)
    order = list(seq); rnd.shuffle(order)
    rows = (len(order) + cols - 1) // cols
    sheet = Image.new('RGB', (cols * cell, rows * (cell + 22)), 'white')
    dr = ImageDraw.Draw(sheet)
    for i, (code, _) in enumerate(order):
        im = Image.open(f'{out}/1_{code}.png').convert('L')
        big = im.resize((16 * scale, 16 * scale), Image.NEAREST)
        x = (i % cols) * cell; y = (i // cols) * (cell + 22)
        sheet.paste(Image.merge('RGB', (big, big, big)), (x + 10, y + 4))
        dr.rectangle([x, y, x + cell - 1, y + cell + 21], outline=(220, 220, 220))
        dr.text((x + 8, y + cell + 2), str(code), fill='black', font=font)
    sheet.save(path)
    return path

PROMPT = ("A grid of 16x16 bitmap glyphs from a Japanese dictionary's bitmap font. Each cell shows one glyph and a numeric code below. "
          "For every code output one line: <code>\\t<char>, the single Unicode character (kanji/kana/symbol) it depicts; write ? if unsure. "
          "Output only the lines.")

def ask(path):
    resp = V.call(path, PROMPT, max_tokens=1500, reasoning="none")
    out = {}
    for line in resp.splitlines():
        m = re.match(r'^\s*(\d+)\s*[\t:|,]\s*(\S)', line)
        if m: out[m.group(1)] = m.group(2)
    return out

a = ask(make_sheet(sample, 8, 6, 150, '/tmp/dj_a.png', 1))
b = ask(make_sheet(sample, 9, 5, 170, '/tmp/dj_b.png', 2))
agree = acc = wrong = 0
for code, t in sample:
    pa, pb = a.get(str(code), '?'), b.get(str(code), '?')
    if pa != '?' and pa == pb:
        agree += 1
        if pa == t: acc += 1
        else: wrong += 1; print('WRONG agree', code, 'truth', t, 'pred', pa)
print(f'agree {agree}/30 acc {acc} wrong {wrong}')
# top-1 single-pass stats
for nm, d in (('A', a), ('B', b)):
    ok = sum(1 for c, t in sample if d.get(str(c)) == t)
    print(nm, 'top1', ok, '/30')
