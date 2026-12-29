#!/usr/bin/env python3
"""Fill narrow (8x16) gaiji for the remaining dictionaries using gpt-6.1-terra vision, sheets of 30."""
import json, os, re, subprocess, sys, time
from PIL import Image, ImageDraw, ImageFont
sys.path.insert(0, '/Users/bj/hermes-workspace/dictapp/scripts')
import vlm_call as V

BASE = '/tmp/narrow_work'
os.makedirs(BASE, exist_ok=True)
missing = json.load(open('/tmp/gaiji_missing.json'))
targets = {t: v for t, v in missing.items() if v['narrow']}
print('targets:', {t: len(v['narrow']) for t, v in targets.items()}, flush=True)
gaijidump = '/Users/bj/hermes-workspace/dictapp/core/target/release/gaijidump'
font = ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 15)

PROMPT = ("A grid of 8x16 bitmap glyphs (half-width font) from a Japanese dictionary: Latin letters with diacritics, IPA, punctuation, symbols. "
          "Each cell has a glyph with a numeric code below it. For every code output one line: <code>\\t<char> — the exact single Unicode character; write ? if unsure. Output only lines.")

results = {}
for title, v in targets.items():
    codes = v['narrow']
    d = os.path.join(BASE, re.sub(r'[^\w]', '_', title)[:40])
    os.makedirs(d, exist_ok=True)
    for f in os.listdir(d): os.remove(os.path.join(d, f))
    inp = "\n".join(f"0:{c}" for c in codes)
    r = subprocess.run([gaijidump, v['book'], d], input=inp.encode(), capture_output=True)
    print(title, 'dumped', r.stdout.decode().count('ok'), '/', len(codes), flush=True)
    mp = {}
    CH = 30
    for s in range(0, len(codes), CH):
        chunk = codes[s:s + CH]
        cols, cell = 8, 100
        rows = (len(chunk) + cols - 1) // cols
        sheet = Image.new('RGB', (cols * cell, rows * (cell * 2 + 22)), 'white')
        dr = ImageDraw.Draw(sheet)
        for i, code in enumerate(chunk):
            p = os.path.join(d, f'0_{code}.png')
            if not os.path.exists(p): continue
            im = Image.open(p).convert('L')
            w, h = im.size
            big = im.resize((w * 8, h * 8), Image.NEAREST)
            x = (i % cols) * cell; y = (i // cols) * (cell * 2 + 22)
            sheet.paste(Image.merge('RGB', (big, big, big)), (x + 10, y + 2))
            dr.text((x + 6, y + cell * 2 + 2), str(code), fill='black', font=font)
        safe = re.sub(r'[^\w]', '_', title)[:20]
        sp = os.path.join(BASE, 'sheet_%s_%d.png' % (safe, s))
        sheet.save(sp)
        for attempt in range(2):
            try:
                resp = V.call_openai(sp, PROMPT, model='gpt-6.1-terra', max_tokens=6000)
                break
            except Exception as e:
                print('  retry', title, s, repr(e)[:80], flush=True)
                time.sleep(3)
                resp = ''
        n = 0
        for line in resp.splitlines():
            m = re.match(r'^\s*(\d+)\s*[\t:|,]\s*(\S)', line)
            if not m: continue
            code, ch = m.group(1), m.group(2)
            if str(code) in {str(c) for c in chunk} and ch != '?':
                mp[str(code)] = ch; n += 1
        print(f'  sheet {s}: got {n}/{len(chunk)}', flush=True)
    results[title] = mp
    print(title, 'total', len(mp), '/', len(codes), flush=True)
    json.dump(results, open('/tmp/narrow_results.json', 'w'), ensure_ascii=False, indent=0)
print('DONE', {t: len(m) for t, m in results.items()})
