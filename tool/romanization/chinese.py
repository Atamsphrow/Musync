"""Les lectures du chinois (pinyin), tirées de pypinyin (licence MIT).

    python3 -I chinese.py <dossier pypinyin> <sortie.gz>

Texte UTF-8 compressé, une ligne par lecture puis une ligne vide :
  « 爱ài » : un caractère et sa lecture la plus courante ;
  « 银行<tab>yín háng » : une expression, seulement quand ses caractères ne s'y
  lisent pas comme d'habitude. Triées ; la plus longue l'emporte.
"""
import gzip
import json
import sys
from pathlib import Path


# Plus courant dans une chanson que la première lecture du dictionnaire.
SUNG = {'得': 'de', '地': 'de', '谁': 'shéi', '誰': 'shéi', '著': 'zhe',
        '长': 'cháng', '長': 'cháng'}
SUNG_PHRASES = {
    '得到': 'dé dào', '得不到': 'dé bú dào', '长大': 'zhǎng dà',
    '長大': 'zhǎng dà', '成长': 'chéng zhǎng', '成長': 'chéng zhǎng',
    # « 地 » après un mot répété : une façon de faire, « de ».
    **{c * 2 + '地': f'{s} {s} de' for c, s in {
        '慢': 'màn', '轻': 'qīng', '輕': 'qīng', '静': 'jìng', '靜': 'jìng',
        '深': 'shēn', '默': 'mò', '渐': 'jiàn', '漸': 'jiàn', '悄': 'qiāo',
        '紧': 'jǐn', '緊': 'jǐn', '偷': 'tōu', '狠': 'hěn', '远': 'yuǎn',
        '遠': 'yuǎn', '傻': 'shǎ', '缓': 'huǎn', '緩': 'huǎn'}.items()},
}


def read(text, characters, phrases, longest):
    out, at = [], 0
    while at < len(text):
        for size in range(min(longest, len(text) - at), 1, -1):
            if text[at:at + size] in phrases:
                out += phrases[text[at:at + size]]
                at += size
                break
        else:
            out.append(characters.get(text[at], text[at]))
            at += 1
    return out


def main(source, target):
    source = Path(source)
    characters = {
        chr(int(code)): sounds.split(',')[0]
        for code, sounds in json.loads(
            (source / 'pinyin_dict.json').read_text('utf-8')).items()
        if 0x3400 <= int(code) <= 0x9fff or int(code) == 0x3007} | SUNG
    every = {
        words: [sounds[0] for sounds in syllables]
        for words, syllables in json.loads(
            (source / 'phrases_dict.json').read_text('utf-8')).items()
        if len(words) == len(syllables)}
    every |= {w: s.split() for w, s in SUNG_PHRASES.items()}
    phrases, longest = {}, 1
    for words in sorted(every, key=lambda w: (len(w), w)):
        if read(words, characters, phrases, longest) != every[words]:
            phrases[words] = every[words]
            longest = max(longest, len(words))
    text = '\n'.join(
        [c + s for c, s in sorted(characters.items())] + ['']
        + [w + '\t' + ' '.join(s) for w, s in sorted(phrases.items())])
    Path(target).write_bytes(gzip.compress(text.encode(), 9, mtime=0))
    print(len(characters), 'caractères,', len(phrases), 'expressions sur',
          len(every), ',', Path(target).stat().st_size, 'octets')


if __name__ == '__main__':
    main(*sys.argv[1:])
