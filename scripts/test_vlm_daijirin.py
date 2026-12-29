#!/usr/bin/env python3
"""Measure VLM accuracy on known DAIJIRIN gaiji glyphs (16x16 -> sheet -> ask codes)."""
import json, os, sys, re
from PIL import Image, ImageDraw, ImageFont
sys.path.insert(0, '/Users/bj/hermes-workspace/dictapp/scripts')
import vlm_call as V

GJ = json.load(open('/Users/bj/hermes-workspace/dictapp/app/Resources/GaijiTables.json'))
zmap = GJ['tables']['DAIJIRIN']['z']
import random
random.seed(3)
items = [(int(k), v) for k, v in zmap.items() if len(v) == 1]
sample = random.sample(items, 30)
truth = {str(c): t for c, t in sample}

out = '/tmp/gd_dj'
scale = 8
cols, cell = 6, 150
rows = (len(sample) + cols - 1) // cols
sheet = Image.new('RGB', (cols * cell, rows * (cell + 22)), 'white')
dr = ImageDraw.Draw(sheet)
font = ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 18)
for i, (code, _) in enumerate(sample):
    im = Image.open(f'{out}/1_{code}.png').convert('L')
    big = im.resize((16 * scale, 16 * scale), Image.NEAREST)
    x = (i % cols) * cell
    y = (i // cols) * (cell + 22)
    sheet.paste(Image.merge('RGB', (big, big, big)), (x + 10, y + 4))
    dr.rectangle([x, y, x + cell - 1, y + cell + 21], outline=(220, 220, 220))
    dr.text((x + 8, y + cell + 2), str(code), fill='black', font=font)
sheet.save('/tmp/dj_sheet.png')
print('sheet', sheet.size)

prompt = (
    "A grid of 16x16 bitmap glyphs from a Japanese dictionary's bitmap font. "
    "Each cell shows one glyph and a numeric code below it. "
    "For every code, output a line: <code>\\t<char> — the single Unicode character (kanji/kana/symbol) it depicts. "
    "If you cannot tell, write ? after the tab. Do not guess wildly; be honest. Output only the lines."
)
resp = V.call('/tmp/dj_sheet.png', prompt, max_tokens=12000)
print(resp)
pred = {}
for line in resp.splitlines():
    m = re.match(r'^\s*(\d+)\s*[\t:|]\s*(\S)', line)
    if m:
        pred[m.group(1)] = m.group(2)
right = 0
for code, t in sample:
    p = pred.get(str(code), '')
    ok = (p == t)
    right += ok
    print(f"{code} truth={t} pred={p} {'OK' if ok else ''}")
print(f"accuracy {right}/{len(sample)}")
