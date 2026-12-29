#!/usr/bin/env python3
"""Prototype: validate 16x16 gaiji bitmap matching against Hiragino Mincho glyphs using DAIJIRIN's known z-map."""
import json, os, subprocess, random, sys
from PIL import Image, ImageDraw, ImageFont
import numpy as np

GJ = json.load(open('/Users/bj/hermes-workspace/dictapp/app/Resources/GaijiTables.json'))
zmap = GJ['tables']['DAIJIRIN']['z']
items = [(int(k), v) for k, v in zmap.items() if len(v) == 1]
random.seed(int(sys.argv[1]) if len(sys.argv) > 1 else 3)
sample = random.sample(items, 30)
book = '/Users/bj/Dictionaries/epwing/1.Kokugo/Daijirin'
out = '/tmp/gd_dj'
os.makedirs(out, exist_ok=True)
for f in os.listdir(out):
    os.remove(os.path.join(out, f))
inp = "\n".join(f"1:{c}" for c, _ in sample)
r = subprocess.run(['/Users/bj/hermes-workspace/dictapp/core/target/release/gaijidump', book, out],
                   input=inp.encode(), capture_output=True)
FONT = '/System/Library/Fonts/ヒラギノ明朝 ProN.ttc'
for idx in range(3):
    try:
        f = ImageFont.truetype(FONT, 16, index=idx)
        print(idx, f.getname())
    except Exception as e:
        print(idx, 'err', e)

def render(ch, font):
    im = Image.new('L', (16, 16), 255)
    d = ImageDraw.Draw(im)
    d.text((8, 8), ch, font=font, fill=0, anchor='mm')
    return (np.asarray(im) < 128).astype(np.uint8)

font = ImageFont.truetype(FONT, 16, index=0)
# candidate pool: CJK unified + ext A + kana + ascii + greek/cyrillic basics
cands = [chr(c) for c in range(0x4E00, 0xA000)] + [chr(c) for c in range(0x3400, 0x4DC0)]
cands += [chr(c) for c in range(0x3040, 0x3100)] + [chr(32 + i) for i in range(95)]
print('candidates', len(cands))
templates = np.stack([render(ch, font) for ch in cands])
print('templates', templates.shape)

def load_glyph(code):
    im = Image.open(f'{out}/1_{code}.png').convert('L')
    return (np.asarray(im) < 128).astype(np.uint8)

hits = 0; hits5 = 0; misses = []
for code, truth in sample:
    g = load_glyph(code)
    # XOR distance
    dist = np.logical_xor(templates, g).sum(axis=(1, 2))
    order = np.argsort(dist)[:5]
    top = [cands[i] for i in order]
    if top[0] == truth: hits += 1
    if truth in top: hits5 += 1
    else: misses.append((code, truth, top))
print(f'top1 {hits}/30 top5 {hits5}/30')
for code, truth, top in misses[:10]:
    print('miss', code, repr(truth), '->', top)
