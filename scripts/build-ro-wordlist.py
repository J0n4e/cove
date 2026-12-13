#!/usr/bin/env python3
"""Expand the rospell ro_RO hunspell dictionary (simple affixes, single-char flags, no continuation classes)
and build Cove's Romanian diacritics word list: plain form -> the ONE diacritic form, only when the plain
form is not itself a word and exactly one diacritic variant exists, minus the plain words of the allow-list
(Sources/Resources/ro_plain_words.txt: real words like "tati" that hunspell lacks; Cove skips them at run time too).
Usage: build-ro-wordlist.py ro_RO.aff ro_RO.dic Sources/Resources/ro_diacritics.bin [Sources/Resources/ro_plain_words.txt]
Source: https://github.com/LibreOffice/dictionaries/tree/master/ro (rospell, GPL 2.0 / LGPL 2.1 / MPL 1.1)."""
import re, sys, zlib, collections

import os
aff_path, dic_path, out_path = sys.argv[1:4]
allow_path = sys.argv[4] if len(sys.argv) > 4 else os.path.join(os.path.dirname(os.path.abspath(out_path)), 'ro_plain_words.txt')
allow = set()
if os.path.exists(allow_path):
    for line in open(allow_path, encoding='utf-8'):
        w = line.strip().lower()
        if w and not w.startswith('#'): allow.add(w)
rules = collections.defaultdict(list)   # flag -> [(kind, cross, strip, add, regex)]
cross = {}
for line in open(aff_path, encoding='utf-8'):
    p = line.split()
    if len(p) >= 4 and p[0] in ('SFX', 'PFX'):
        if len(p) == 4 and p[2] in 'YN':
            cross[p[1]] = p[2] == 'Y'; continue
        kind, flag, strip, add = p[0], p[1], p[2], p[3]
        cond = p[4] if len(p) > 4 else '.'
        strip = '' if strip == '0' else strip
        add = '' if add == '0' else add
        rx = re.compile((cond + '$') if kind == 'SFX' else ('^' + cond))
        rules[flag].append((kind, strip, add, rx))

def sfx(word, flags):
    out = []
    for f in flags:
        for kind, strip, add, rx in rules.get(f, []):
            if kind == 'SFX' and rx.search(word) and word.endswith(strip):
                out.append((word[:len(word) - len(strip)] + add, f))
    return out

def pfx(word, flags):
    out = []
    for f in flags:
        for kind, strip, add, rx in rules.get(f, []):
            if kind == 'PFX' and rx.search(word) and word.startswith(strip):
                out.append((add + word[len(strip):], f))
    return out

words = set()
with open(dic_path, encoding='utf-8') as fh:
    next(fh)
    for line in fh:
        line = line.strip()
        if not line: continue
        w, _, fl = line.partition('/')
        fl = fl.split()[0] if fl else ''
        words.add(w)
        sf = sfx(w, fl)
        for s, _ in sf: words.add(s)
        for p, pf in pfx(w, fl):
            words.add(p)
            if cross.get(pf):
                for s, sflag in sfx(p, fl):
                    if cross.get(sflag): words.add(s)

TABLE = str.maketrans('ăâîșțşţĂÂÎȘȚŞŢ', 'aaiststAAISTST')
def strip(w): return w.translate(TABLE)
def norm(w): return w.replace('ş', 'ș').replace('ţ', 'ț').replace('Ş', 'Ș').replace('Ţ', 'Ț')

low = set()
for w in words:
    if not w or "'" in w or '.' in w or any(ch.isdigit() for ch in w): continue
    for part in w.split('-'):   # "într-o", "s-a": Cove compares word by word
        if part: low.add(norm(part.lower()))
plain_words = {w for w in low if strip(w) == w}
variants = collections.defaultdict(set)
for w in low:
    s = strip(w)
    if s != w: variants[s].add(w)
certain = {s: next(iter(v)) for s, v in variants.items() if len(v) == 1 and s not in plain_words and s not in allow}
removed = sorted(s for s, v in variants.items() if len(v) == 1 and s not in plain_words and s in allow)
ambiguous = sum(1 for s, v in variants.items() if len(v) > 1 or s in plain_words)
unclear = sorted(s for s, v in variants.items() if (len(v) > 1 or s in plain_words) and s not in allow)

def front(ws):
    out, prev = [], ''
    for w in sorted(ws):
        n = 0
        while n < len(prev) and n < len(w) and n < 35 and prev[n] == w[n]: n += 1
        out.append(chr(48 + n) + w[n:]); prev = w
    return out

text = '\n'.join(front(certain.values()) + ['#'] + front(unclear)) + '\n'
c = zlib.compressobj(9, zlib.DEFLATED, -15)   # raw DEFLATE = Apple's COMPRESSION_ZLIB
blob = c.compress(text.encode('utf-8')) + c.flush()
open(out_path, 'wb').write(blob)
print('allow-list', len(allow), 'removed from certain', removed)
print('forms', len(words), 'lower', len(low), 'certain', len(certain), 'unclear', len(unclear), 'bytes', len(blob))
