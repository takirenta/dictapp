#!/usr/bin/env python3
"""Sweep rendering configs for gaiji 16x16 matching accuracy on DAIJIRIN known z-map."""
import json, os, random
from PIL import Image, ImageDraw, ImageFont
import numpy as np

GJ = json.load(open('/Users/bj/hermes-workspace/dictapp/app/Resources/GaijiTables.json'))
zmap = GJ['tables']['DAIJIRIN']['z']
items = [(int(k), v) for k, v in zmap.items() if len(v) == 1]
random.seed(3)
sample = random.sample(items, 30)
out = '/tmp/gd_dj'

def load_glyph(code):
    im = Image.open(f'{out}/1_{code}.png').convert('L')
    return (np.asarray(im) < 128).astype(np.uint8)

cands = [chr(c) for c in range(0x4E00, 0xA000)] + [chr(c) for c in range(0x3400, 0x4DC0)]
cands += [chr(c) for c in range(0x3040, 0x3100)] + [chr(32 + i) for i in range(95)]
glyphs = {code: load_glyph(code) for code, _ in sample}

FONTS = [
    ('mincho', '/System/Library/Fonts/ヒラギノ明朝 ProN.ttc', 0),
    ('mincho6', '/System/Library/Fonts/ヒラギノ明朝 ProN.ttc', 2),
]
import glob
for f in glob.glob('/System/Library/Fonts/*.ttc') + glob.glob('/System/Library/Fonts/*.ttf'):
    b = os.path.basename(f)
    if any(k in b for k in ('ヒラギノ角ゴ', 'Hiragino Sans')):
        FONTS.append((b[:16], f, 0))
        FONTS.append((b[:16] + '#6', f, 2 if 'W' in b else 1))

def render_all(font, threshold=128, scale=1):
    ims = []
    for ch in cands:
        if scale == 1:
            im = Image.new('L', (16, 16), 255)
            ImageDraw.Draw(im).text((8, 8), ch, font=font, fill=0, anchor='mm')
        else:
            im = Image.new('L', (scale * 16, scale * 16), 255)
            ImageDraw.Draw(im).text((scale * 8, scale * 8), ch, font=font, fill=0, anchor='mm')
            im = im.resize((16, 16), Image.BOX)
        ims.append((np.asarray(im) < threshold).astype(np.uint8))
    return np.stack(ims)

results = []
for name, path, idx in FONTS:
    for size in (15, 16, 17):
        try:
            font = ImageFont.truetype(path, size, index=idx)
        except Exception:
            continue
        for th in (128, 180, 220):
            T = render_all(font, threshold=th)
            hits = 0; hits5 = 0
            for code, truth in sample:
                g = glyphs[code]
                dist = np.logical_xor(T, g).sum(axis=(1, 2))
                order = np.argsort(dist)[:5]
                top = [cands[i] for i in order]
                if top[0] == truth: hits += 1
                if truth in top: hits5 += 1
            results.append((hits, hits5, name, size, th))
            print(f'{hits:2d}/30 top5 {hits5:2d} | {name} size={size} th={th}')
results.sort(reverse=True)
print('BEST', results[:5])
