#!/usr/bin/env python3
"""48px gaiji template matching test (hiragino mincho at 48) on DAIJIRIN known glyphs."""
import json, sys
from PIL import Image, ImageDraw, ImageFont
import numpy as np

sample = [tuple(x) for x in json.load(open('/tmp/dj_sample.json'))]
truth = {str(c): t for c, t in sample}
cands = [chr(c) for c in range(0x4E00, 0xA000)] + [chr(c) for c in range(0x3400, 0x4DC0)]
cands += [chr(c) for c in range(0x3040, 0x3100)] + [chr(32 + i) for i in range(95)]
print('candidates', len(cands))
FONT = '/System/Library/Fonts/ヒラギノ明朝 ProN.ttc'
for idx, name in ((0, 'minchoW3'), (2, 'minchoW6')):
    font = ImageFont.truetype(FONT, 48, index=idx)
    T = []
    for ch in cands:
        im = Image.new('L', (48, 48), 255)
        ImageDraw.Draw(im).text((24, 24), ch, font=font, fill=0, anchor='mm')
        T.append((np.asarray(im) < 128).astype(np.uint8))
    T = np.stack(T)
    top1 = top5 = top20 = 0
    for code, t in sample:
        g = (np.asarray(Image.open(f'/tmp/gd48/1_{code}_f3.png').convert('L')) < 128).astype(np.uint8)
        dist = np.logical_xor(T, g).sum(axis=(1, 2))
        order = np.argsort(dist)
        tops = [cands[i] for i in order[:20]]
        if tops[0] == t: top1 += 1
        if t in tops[:5]: top5 += 1
        if t in tops: top20 += 1
    print(name, 'top1', top1, 'top5', top5, 'top20', top20, '/30')
