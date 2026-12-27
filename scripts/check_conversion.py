"""Exercise the released engine through its two public evaluation paths."""
import subprocess

from evaluate import BINARY, CACHE, DICTIONARY, STANDARD, convert, datasets, mck_match

CASES = [
    ("はし", "川にかかる", "橋"),
    ("はし", "ご飯を食べるために使う一膳の", "箸"),
    ("あめ", "明日の天気は", "雨"),
    ("あめ", "お菓子の中で好きなのは、甘い", "飴"),
    ("こうえん", "子供と滑り台で遊ぶために近くの", "公園"),
    ("こうえん", "大学の教授に依頼した基調", "講演"),
    ("こうかい", "映画の一般", "公開"),
    ("こうかい", "やらずに終わってとても", "後悔"),
    ("てんきははれ", "明日の", "天気は晴れ"),
    ("こうえんにいく", "子供と一緒に近くの", "公園に行く"),
    ("あしたのてんき", "気になるのは", "明日の天気"),
    ("はしをわたる", "川の向こうに行くために", "橋を渡る"),
    ("おいしい", "この料理はとても", "美味しい"),
]


def replay_inputs(cycles):
    return [{"id": str(i), "reading": reading, "left": left}
            for i, (reading, left, _) in enumerate(CASES * cycles)]


def check_replay(rows):
    for i, row in enumerate(rows):
        reading, _, expected = CASES[i % len(CASES)]
        if (row["candidates"][0] != expected or len(row["strokesNS"]) != len(reading)
                or row["generatedTokens"] > len(row["modelText"].encode("utf-8")) + 3
                or min(row["strokesNS"]) <= 0 or row["commitNS"] < row["contextNS"]):
            raise ValueError(f"replay failed at {i}: {row}")


def check_context(weight):
    preferred = {"reading": "あめ", "surface": "飴"}
    oversized = {"reading": "かな" * 140, "surface": "仮名" * 140}
    requests = [
        {"id": "neutral", "reading": "きかん"},
        {"id": "right", "reading": "きかん", "right": "の設計"},
        {"id": "initial", "reading": "あめ"},
        {"id": "choice", "reading": "あめ", "corrections": [preferred]},
        {"id": "cleared", "reading": "あめ"},
        {"id": "newest-too-long", "reading": "あめ", "corrections": [preferred, oversized]},
        {"id": "oldest-too-long", "reading": "あめ", "corrections": [oversized, preferred]},
        {"id": "whole", "reading": "さんかして、", "left": "大会に"},
    ]
    rows = convert(requests, weight)
    top = [r["candidates"][0] for r in rows]
    if top[:-1] != ["期間", "機関", "雨", "飴", "雨", "雨", "飴"]:
        raise ValueError(f"context or correction regression: {top}")
    choices = rows[-1]["candidates"]
    if "参加して、" not in choices or {"参加", "参加し", "参加して"}.intersection(choices):
        raise ValueError(f"incomplete candidate for whole reading: {choices}")
    context = {"reading": "けっさい", "left": "上司に求める"}
    previous = {"reading": "けっさい", "surface": "決済"}
    fresh, dropped = convert([{**context, "id": "fresh"},
                              {**context, "id": "dropped", "corrections": [previous, oversized]}], weight)
    if fresh["candidates"] != dropped["candidates"]:
        raise ValueError("discarded corrections still affect the order of candidates")
    check_replay(convert(replay_inputs(1), weight, replay=True))
    print(weight.name, "context, correction records and session replay passed")


def check_scores():
    mck, ajimee = datasets()
    sample = mck[::20]
    inputs = [{"id": x["id"], "reading": x["reading"], "left": x["context"]} for x in sample]
    more = ajimee[::10]
    inputs.extend({"id": str(x["index"]), "reading": x["input"], "left": x["context_text"]} for x in more)
    rows = convert(inputs)
    good = sum(mck_match(item, row["candidates"][0]) for item, row in zip(sample, rows))
    hits = sum(row["candidates"][0] in item["expected_output"]
               for item, row in zip(more, rows[len(sample):], strict=True))
    print(f"MCK-Bench 400 sample {good}/{len(sample)}, AJIMEE-Bench sample {hits}/{len(more)}")
    if good < len(sample) * 0.60 or hits < len(more) * 0.55:
        raise ValueError("conversion accuracy below smoke threshold")


if __name__ == "__main__":
    for model in (STANDARD, CACHE / "Q8_0.gguf", CACHE / "v3.2.gguf"):
        check_context(model)
    long_reading = "あ" * 54
    row, = convert([{"id": "long", "reading": long_reading}], replay=True)
    if len(row["strokesNS"]) != len(long_reading) or row["commitNS"] < row["contextNS"]:
        raise ValueError("incomplete replay for a surface longer than a stored term")
    check_scores()
    for args, payload in [
        ([DICTIONARY, CACHE / "missing.gguf"], '{"id":"a","reading":"あめ"}'),
        ([DICTIONARY, STANDARD], '{"id":"a","reading":""}'),
        ([DICTIONARY, STANDARD], "not JSON"),
    ]:
        bad = subprocess.run([BINARY, *args], input=payload, text=True, capture_output=True)
        if bad.returncode != 1 or bad.stdout:
            raise ValueError("invalid CLI request must fail without a prediction")
