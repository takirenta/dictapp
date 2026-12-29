#!/usr/bin/env python3
"""Validate VLM accuracy for narrow (8x16) glyphs against DAIJIRIN known h-map."""
import json, re, random, sys, os, subprocess
from PIL import Image, ImageDraw, ImageFont
sys.path.insert(0, '/Users/bj/hermes-workspace/dictapp/scripts')
import vlm_call as V

GJ = json.load(open('/Users/bj/hermes-workspace/dictapp/app/Resources/GaijiTables.json'))
hmap = GJ['tables']['DAIJIRIN']['h']
items = [(int(k), v) for k, v in hmap.items() if len(v) == 1]
print('h candidates', len(items))
random.seed(5)
sample = random.sample(items, min(30, len(items)))
out = '/tmp/gd_dj_h'
os.makedirs(out, exist_ok=True)
for f in os.listdir(out): os.remove(os.path.join(out, f))
book = '/Users/bj/Dictionaries/epwing/1.Kokugo/Daijirin'
inp = "\n".join(f"0:{c}" for c, _ in sample)
r = subprocess.run(['/Users/bj/hermes-workspace/dictapp/core/target/release/gaijidump', book, out], input=inp.encode(), capture_output=True)
print('dumped ok:', r.stdout.decode().count('ok'))

scale = 8; cols, cell = 8, 100
rows = (len(sample) + cols - 1) // cols
sheet = Image.new('RGB', (cols * cell, rows * (cell * 2 + 22)), 'white')
dr = ImageDraw.Draw(sheet)
font = ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 15)
for i, (code, _) in enumerate(sample):
    im = Image.open(f'{out}/0_{code}.png').convert('L'); w, h = im.size
    big = im.resize((w * scale, h * scale), Image.NEAREST)
    x = (i % cols) * cell; y = (i // cols) * (cell * 2 + 22)
    sheet.paste(Image.merge('RGB', (big, big, big)), (x + 10, y + 2))
    dr.rectangle([x, y, x + cell - 1, y + cell * 2 + 21], outline=(220, 220, 220))
    dr.text((x + 6, y + cell * 2 + 2), str(code), fill='black', font=font)
sheet.save('/tmp/dj_h_sheet.png')
print('sheet', sheet.size)

PROMPT = ("A grid of 8x16 bitmap glyphs (half-width font) from a Japanese dictionary: Latin letters with diacritics, IPA, punctuation, symbols. "
          "Each cell has a glyph with a numeric code below it. For every code output one line: <code>\\t<char> — the exact single Unicode character; write ? if unsure. Output only lines.")
for name, fn in (('deepseek', lambda: V.call('/tmp/dj_h_sheet.png', PROMPT, max_tokens=2000, reasoning="none")),
                 ('gpt', lambda: V.call_openai('/tmp/dj_h_sheet.png', PROMPT, model='gpt-6.1-terra', max_tokens=6000))):
    try:
        resp = fn()
    except Exception as e:
        print(name, 'ERR', e); continue
    pred = {}
    for line in resp.splitlines():
        m = re.match(r'^\s*(\d+)\s*[\t:|,]\s*(\S)', line)
        if m: pred[m.group(1)] = m.group(2)
    ok = sum(1 for c, t in sample if pred.get(str(c)) == t)
    print(name, 'top1', ok, '/', len(sample), 'parsed', len(pred))
    for c, t in sample:
        if pred.get(str(c)) != t: print('   miss', c, repr(t), repr(pred.get(str(c))))
