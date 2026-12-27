"""Index readings of common words for bounded, single-flick corrections."""
from collections import defaultdict
import struct

from assets import CACHE, VENDOR, digest
from associations import word_key


def readings(shard):
    data = shard.read_bytes()
    count, = struct.unpack_from("<H", data)
    offsets = struct.unpack_from(f"<{count}I", data, 2) + (len(data),)
    for start, end in zip(offsets, offsets[1:]):
        size, = struct.unpack_from("<H", data, start)
        if not size:
            continue
        reading, *surfaces = data[start + 2 + 10 * size:end].decode().split("\t")
        if len(surfaces) != size:
            raise ValueError(f"malformed reading in {shard}")
        if not 2 <= len(reading) <= 9:
            continue
        if not all("ァ" <= x <= "ヶ" or x == "ー" for x in reading):
            continue
        key = sum((ord(x) - 0x30A0) << (7 * i) for i, x in enumerate(reading))
        for i, surface in enumerate(surfaces):
            score, = struct.unpack_from("<f", data, start + 8 + i * 10)
            yield key, surface or reading, score


def build():
    with (CACHE / "Associations.bin").open("rb") as f:
        signature, size = struct.unpack("<4sI", f.read(8))
        if signature != b"IME1":
            raise ValueError("invalid vector index")
        vectors = {key: i for i, (key,) in enumerate(struct.iter_unpack("<Q", f.read(8 * size)))}
    groups = defaultdict(dict)
    for shard in (VENDOR / "dic/Dictionary/louds").glob("*.loudstxt3"):
        for key, word, score in readings(shard):
            index = vectors.get(word_key(word))
            if index is not None:
                terms = groups[key]
                terms[word, index] = max(score, terms.get((word, index), -float("inf")))
    rows = []
    texts = bytearray()
    for key, terms in sorted(groups.items()):
        for word, index in sorted(terms, key=lambda item: (-terms[item], item))[:8]:
            rows.append((key, index, len(texts)))
            texts.extend(word.encode())
    if not rows:
        raise ValueError("empty reading index")
    output = CACHE / "FlickWords.bin"
    with output.open("wb") as f:
        f.write(struct.pack("<4sII", b"IME2", len(rows), size))
        for record in rows:
            f.write(struct.pack("<QII", *record))
        f.write(texts)
    print(output.name, len(rows), "words", output.stat().st_size, digest(output))


if __name__ == "__main__":
    build()
