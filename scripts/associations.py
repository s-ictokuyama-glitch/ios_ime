"""Build a read-only index of common Japanese words from chiVe 1.3 mc90."""
import itertools
import math
import re
import struct
import tarfile

from assets import CACHE, digest, fetch


def word_key(word):
    key = 14695981039346656037
    for char in word:
        key = (key ^ ord(char)) * 1099511628211 & 0xFFFFFFFFFFFFFFFF
    return key


def pack(line):
    word, *values = line.split()
    if len(word) > 6 or not re.search("[一-龥ァ-ヶ]", word):
        return None
    if len(values) != 300:
        raise ValueError("unexpected chiVe dimensions")
    floats = list(map(float, values))
    scale = 46 / math.sqrt(sum(x * x for x in floats))
    row = [max(-8, min(7, round(x * scale))) for x in floats]
    inverse_norm = 1 / math.sqrt(sum(x * x for x in row))
    packed = bytes((a + 8) | ((b + 8) << 4) for a, b in zip(row[::2], row[1::2]))
    return word_key(word), struct.pack("<f", inverse_norm) + packed


def build():
    source = fetch("chive.tgz")
    output = CACHE / "Associations.bin"
    with tarfile.open(source, "r|gz") as archive:
        for member in archive:
            if member.name != "chive-1.3-mc90/chive-1.3-mc90.txt":
                continue
            lines = archive.extractfile(member)
            if lines.readline().split() != [b"410533", b"300"]:
                raise ValueError("unexpected chiVe release")
            rows = [entry for line in itertools.islice(lines, 140_000)
                    if (entry := pack(line.decode("utf-8")))]
            break
        else:
            raise ValueError("missing chiVe vocabulary")
    rows.sort()
    if len({key for key, _ in rows}) != len(rows):
        raise ValueError("duplicate word key")
    with output.open("wb") as stream:
        stream.write(struct.pack("<4sI", b"IME1", len(rows)))
        for key, _ in rows:
            stream.write(struct.pack("<Q", key))
        for _, vector in rows:
            stream.write(vector)
    print(output.name, output.stat().st_size, digest(output))


if __name__ == "__main__":
    build()
