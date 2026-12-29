#!/usr/bin/env python3
"""Per-glyph (single image) VLM accuracy test on DAIJIRIN known glyphs."""
import json, re, random, sys
from PIL import Image
sys.path.insert(0, '/Users/bj/hermes-workspace/dictapp/scripts')
import vlm_call as V

GJ = json.load(open('/Users/bj/hermes-workspace/dictapp/app/Resources/GaijiTables.json'))
zmap = GJ['tables']['DAIJIRIN']['z']
random.seed(3)
sample = random.sample([(int(k), v) for k, v in zmap.items() if len(v) == 1], 30)
out = '/tmp/gd_dj'
PROMPT = ("This is a single glyph from a Japanese dictionary's 16x16 bitmap font (4x upscaled). "
          "Reply with exactly one character: the Unicode kanji/kana/symbol it shows, or ? if you cannot tell. No explanation.")
ok = 0
for code, t in sample:
    im = Image.open(f'{out}/1_{code}.png').convert('L').resize((64, 64), Image.NEAREST)
    im.convert('RGB').save('/tmp/one.png')
    r = V.call('/tmp/one.png', PROMPT, max_tokens=50, reasoning="none")
    ch = r.strip()[:1] if r.strip() else '?'
    if ch == t: ok += 1
    else: print('miss', code, t, '->', repr(r.strip()[:12]))
print('per-glyph accuracy', ok, '/30')
