"""Le petit dictionnaire japonais de Musync, tiré d'IPADIC.

    python3 -I japanese.py <dicdir d'IPADIC compilé> <sortie.gz>

IPADIC pèse 50 Mo. Musync n'en garde que ce qui sert à LIRE une ligne :
  - la prononciation, pas la grammaire ;
  - sans les noms de lieux, de personnes et d'entreprises trop rares ;
  - ses 1 316 catégories regroupées en 255, d'après leurs enchaînements.

Format (petit-boutiste), après gzip :
  u32 mots, u32 classes (n), u32 lettres, u32 classe d'un nom inconnu
  u32[mots+1]     début de chaque mot dans les lettres
  u32[mots+1]     début de chaque lecture dans les lectures
  i16[n*n]        coût d'enchaînement [avant*n + après] ; 0 : bord de ligne
  i16[mots]       coût
  u16[lettres]    les mots, triés
  u8[mots]        classe
  u8[mots]        1 : collé au mot d'avant ; 2 : colle le mot d'après
  u8[...]         les lectures : katakana moins 0x30A0
"""
import gzip
import re
import struct
import sys
from pathlib import Path

import numpy as np

CLASSES = 255
NOUN = 1285  # 名詞,一般 chez IPADIC
# Au-delà, un nom propre ne se rencontre pas dans une chanson.
PLACE_COST = 6000
PERSON_COST = 7500
KATAKANA = re.compile(r'[\u30a1-\u30fc]+')
KANA = re.compile(r'[\u3041-\u3096\u30a1-\u30fc]+')
HAN = re.compile(r'[\u3005\u3400-\u9fff\uf900-\ufaff]')
# Ces mots se disent d'un trait avec celui d'avant : « itta », « yonde ».
GLUED_PARTICLES = {'て', 'で', 'ば', 'ちゃ', 'じゃ', 'たり', 'だり'}
# IPADIC lit des journaux ; une chanson veut souvent l'autre lecture.
# (mot, lecture) : ce qui s'ajoute à son coût.
RECOST = {
    ('行っ', 'オコナッ'): 6000,
    ('二人', 'フタリ'): -5000, ('一人', 'ヒトリ'): -5000,
    ('何人', 'ナニビト'): 6000, ('何人', 'ナンピト'): 6000,
    ('身体', 'カラダ'): -6000, ('明日', 'アス'): 3000,
    ('傍', 'ハタ'): 6000, ('傍', 'ソバ'): -4000, ('他', 'タ'): 3000, ('後', 'ノチ'): 2000,
}
RESAID = {'日本': 'ニホン', '言う': 'イウ', '云う': 'イウ'}
# Mots absents ou écartés : même catégorie que « 名前 ».
ADDED = {
    '何年': 'ナンネン', '何回': 'ナンカイ', '何人': 'ナンニン',
    '富士山': 'フジサン', '一日中': 'イチニチジュー',
    '二人きり': 'フタリキリ', '一人きり': 'ヒトリキリ',
    '二人': 'フタリ', '一人': 'ヒトリ', '三人': 'サンニン',
    '四人': 'ヨニン', '五人': 'ゴニン',
}
ADDED_COST = 2500


def entries(path):
    """Every (surface, class id, cost, features) of a compiled dictionary."""
    data = path.read_bytes()
    _, _, _, count, _, _, dsize, tsize, fsize, _ = struct.unpack_from('<10I', data)
    trie = data[72:72 + dsize]
    tokens = data[72 + dsize:72 + dsize + tsize]
    features = data[72 + dsize + tsize:72 + dsize + tsize + fsize]
    base = np.frombuffer(trie, '<i4')[0::2].tolist()
    check = np.frombuffer(trie, '<u4')[1::2].tolist()
    found = []
    stack = [(base[0], b'')]
    while stack:
        at, word = stack.pop()
        if at < len(base) and check[at] == at and base[at] < 0:
            value = -base[at] - 1
            for k in range(value >> 8, (value >> 8) + (value & 255)):
                left, _, _, cost, feature, _ = struct.unpack_from(
                    '<HHHhII', tokens, k * 16)
                end = features.index(b'\0', feature)
                found.append((word.decode(), left, cost,
                              features[feature:end].decode().split(',')))
        for c in range(256):
            to = at + c + 1
            if to < len(base) and check[to] == at:
                stack.append((base[to], word + bytes([c])))
    assert len(found) == count, (len(found), count)
    return found


def is_kept(word, cost, feature):
    if len(feature) < 9 or not KATAKANA.fullmatch(feature[8]):
        return False
    if KATAKANA.fullmatch(word):
        return False  # read letter by letter just as well
    if not (HAN.search(word) or KANA.fullmatch(word)):
        return False
    if feature[1] == '固有名詞':
        if not HAN.search(word):
            return False
        if feature[2] == '人名':
            return cost < PERSON_COST
        if feature[2] == '地域':
            return cost < PLACE_COST
        return False
    return True


def joins(word, feature):
    """1 when said in one go with the word before, 2 with the one after."""
    kind, sub, inflection = feature[0], feature[1], feature[4]
    if kind == '接頭詞':
        return 2
    if kind == '助動詞':
        return 0 if inflection in ('特殊・ダ', '特殊・デス') else 1
    if kind == '助詞' and sub == '接続助詞':
        return 1 if word in GLUED_PARTICLES else 0
    if kind == '動詞' and sub == '非自立':
        return 1 if word[0] in 'てでちじ' else 0
    return 1 if sub == '接尾' else 0


def clusters(matrix, weights):
    """The ids grouped by how they follow each other (k-means)."""
    points = np.hstack([matrix, matrix.T]).astype(np.float32)
    rng = np.random.default_rng(1)
    used = np.flatnonzero(weights)
    centres = points[rng.choice(used, CLASSES, replace=False,
                                p=weights[used] / weights[used].sum())]
    for _ in range(40):
        distance = ((points[used] ** 2).sum(1)[:, None]
                    - 2 * points[used] @ centres.T + (centres ** 2).sum(1))
        nearest = distance.argmin(1)
        for k in range(CLASSES):
            mine = used[nearest == k]
            if len(mine):
                centres[k] = np.average(points[mine], 0, weights[mine])
    group = np.zeros(len(points), int)
    group[used] = nearest
    return group


def main(source, target):
    source = Path(source)
    raw = (source / 'matrix.bin').read_bytes()
    size, _ = struct.unpack_from('<HH', raw)
    # Stored right id by right id: cost[left word][right word].
    matrix = np.frombuffer(raw, '<i2', offset=4).reshape(size, size).T
    best = {}
    added = [(word, NOUN, ADDED_COST, ['名詞', '一般'] + ['*'] * 6 + [said])
             for word, said in ADDED.items()]
    for word, group, cost, feature in entries(source / 'sys.dic') + added:
        if len(feature) > 8:
            cost += RECOST.get((word, feature[8]), 0)
            feature[8] = RESAID.get(word, feature[8])
            if 'いう' in word:  # « to iu », jamais « to yū »
                feature[8] = re.sub('ユ[ーウ]', 'イウ', feature[8])
        if is_kept(word, cost, feature):
            key = (word, group, joins(word, feature))
            if key not in best or cost < best[key][0]:
                # « でしょう » is one long sound: deshō.
                drags = word == 'う' and feature[0] == '助動詞'
                best[key] = (cost, 'ー' if drags else feature[8])
    weights = np.zeros(size)
    for (_, group, _) in best:
        weights[group] += 1
    # A particle is one entry but in every sentence.
    weights = np.where(weights > 0, np.sqrt(weights) + 5, 0)
    weights[0] = 50  # start and end of a line
    group_of = clusters(matrix, weights)
    costs = np.zeros((CLASSES, CLASSES))
    for a in range(CLASSES):
        for b in range(CLASSES):
            one, two = np.flatnonzero(group_of == a), np.flatnonzero(group_of == b)
            one, two = one[weights[one] > 0], two[weights[two] > 0]
            if len(one) and len(two):
                costs[a, b] = np.average(
                    np.average(matrix[np.ix_(one, two)], 0, weights[one]),
                    0, weights[two])
    # Same word, same class, same reading: only the cheapest can win.
    merged = {}
    for (word, group, join), (cost, reading) in best.items():
        key = (word, int(group_of[group]))
        if key not in merged or cost < merged[key][0]:
            merged[key] = (cost, reading, join)
    rows = sorted((w, g, *v) for (w, g), v in merged.items())
    letters = ''.join(r[0] for r in rows)
    starts = np.cumsum([0] + [len(r[0]) for r in rows], dtype='<u4')
    readings = np.cumsum([0] + [len(r[3]) for r in rows], dtype='<u4')
    # The start of a line is class 0 in Musync: swap it into place.
    zero = group_of[0]
    order = np.arange(CLASSES)
    order[[0, zero]] = order[[zero, 0]]
    out = b''.join([
        struct.pack('<4I', len(rows), CLASSES, len(letters),
                    order[group_of[NOUN]]),
        starts.tobytes(), readings.tobytes(),
        np.clip(costs[np.ix_(order, order)], -32768, 32767).round()
        .astype('<i2').tobytes(),
        np.array([r[2] for r in rows], '<i2').tobytes(),
        letters.encode('utf-16-le'),
        np.array([order[r[1]] for r in rows], 'u1').tobytes(),
        np.array([r[4] for r in rows], 'u1').tobytes(),
        bytes(ord(c) - 0x30a0 for r in rows for c in r[3]),
    ])
    assert all(ord(c) < 0x10000 for c in letters)
    Path(target).write_bytes(gzip.compress(out, 9, mtime=0))
    print(len(rows), 'mots,', len(out), 'octets,',
          Path(target).stat().st_size, 'compressé')


if __name__ == '__main__':
    main(*sys.argv[1:])
