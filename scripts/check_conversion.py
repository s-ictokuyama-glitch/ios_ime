"""Exercise the released engine through its two public evaluation paths."""
from pathlib import Path
from shutil import copyfile
import subprocess
from tempfile import TemporaryDirectory
from unittest.mock import patch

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


def check_profile(weight):
    bridge = {"profile": "土木工学", "topic": "橋梁と河川", "style": "丁寧語", "preference": "橋を使う"}
    chopsticks = {"profile": "料理人", "topic": "食器とご飯", "style": "丁寧語", "preference": "箸を使う"}
    long_context = {"left": "🦠" * 40, "right": "👩🏼‍💻" * 40}
    inputs = [
        {"id": "initial"},
        {"id": "bridge", "profile": bridge},
        {"id": "chopsticks", "profile": chopsticks},
        {"id": "clear"},
        {"id": "long", **long_context},
        {"id": "long-profile", **long_context, "profile": chopsticks},
    ]
    rows = convert([{"reading": "はし", **item} for item in inputs], weight, replay=True)
    top = [row["candidates"][0] for row in rows]
    if top[1:3] != ["橋", "箸"] or top[0] != top[3]:
        raise ValueError(f"profile edit or removal failed: {top}")
    if not rows[4]["promptTokens"] < rows[5]["promptTokens"] < 256:
        raise ValueError("shortening the context lost the profile")
    print(weight.name, "profile changes, removal and long context passed")


def check_invalid_word():
    with TemporaryDirectory() as directory:
        index = Path(directory) / "Associations.bin"
        copyfile(CACHE / index.name, index)
        words = (CACHE / "FlickWords.bin").read_bytes()
        target = "バス".encode()
        index.with_name("FlickWords.bin").write_bytes(words.replace(target, b"\xff" + target[1:]))
        with patch("evaluate.ASSOCIATIONS", index):
            broken, intact = convert([
                {"id": "invalid", "reading": "はす", "left": "駅前の停留所で待つ路線"},
                {"id": "valid", "reading": "きよう", "left": "昨日の翌日は"},
            ])
    if ("correctedReading" in broken or "correctionOffset" in broken
            or any("\ufffd" in word for word in broken["candidates"])
            or intact.get("correctedReading") != "きょう" or intact["candidates"][0] != "今日"):
        raise ValueError(f"invalid UTF-8 must only suppress the affected correction: {broken}, {intact}")
    print("Invalid UTF-8 skipped, valid correction preserved")


def check_flicks():
    changes = [
        ("はす", "駅前の停留所で待つ路線", "ばす", 0, "バス"),
        ("ひあの", "クラシック音楽の演奏、鍵盤を弾く", "ぴあの", 0, "ピアノ"),
        ("きよう", "昨日の翌日は", "きょう", 1, "今日"),
        ("がつこう", "小学生が通う", "がっこう", 1, "学校"),
        ("しやしん", "一眼レフカメラで撮った", "しゃしん", 1, "写真"),
        ("ししん", "一眼レフカメラで撮った", "しゃしん", 1, "写真"),
        ("きようはいいてんきですね", "昨日の翌日は", "きょうはいいてんきですね", 1, "今日はいい天気ですね"),
        ("えきまでのはす", "停留所で待つ路線", "えきまでのばす", 5, "駅までのバス"),
        ("てんしははれ", "雪や雨の予報と明日の", "てんきははれ", 2, "天気は晴れ"),
        ("わたしはひあのをひく", "クラシック音楽の演奏、鍵盤を弾く", "わたしはぴあのをひく", 4, "私はピアノを弾く"),
        ("ねか", "動物の犬と", "ねこ", 1, "猫"),
        ("てんか", "雪や雨の予報と明日の", "てんき", 2, "天気"),
    ]
    inputs = [{"id": str(i), "reading": r, "left": left} for i, (r, left, *_) in enumerate(changes)]
    for row, (reading, _, fixed, offset, surface) in zip(convert(inputs), changes, strict=True):
        if (row.get("correctedReading") != fixed or row.get("correctionOffset") != offset
                or row["candidates"][0] != surface or reading not in row["candidates"]):
            raise ValueError(f"wrong flick correction: {row}")
    keep = [
        {"id": "unknown", "reading": "きよう"},
        {"id": "strong", "reading": "かんこう", "left": "旅行や名所巡りを楽しむ"},
        {"id": "weak", "reading": "かいき", "left": "社長と役員による定例"},
        {"id": "bench", "reading": "こうえんのべんち", "left": "天気がよいので"},
        {"id": "choice", "reading": "きよう", "left": "昨日の翌日は",
         "corrections": [{"reading": "きよう", "surface": "起用"}]},
    ]
    for row in convert(keep):
        if "correctedReading" in row or "correctionOffset" in row:
            raise ValueError(f"unexpected flick correction: {row}")
    persimmon, = convert([{"id": "fruit", "reading": "かき", "left": "秋に赤く実る果物の"}], live=True)
    if (persimmon["candidates"][0] != "柿" or "correctedReading" in persimmon
            or "correctionOffset" in persimmon):
        raise ValueError(f"wrong reading for a matching surface: {persimmon}")
    live = inputs[:3] + [inputs[5]] + inputs[-3:]
    for row in convert(live, live=True):
        reading, _, fixed, offset, surface = changes[int(row["id"])]
        highlighted = reading[:offset] + "│" + reading[offset:] if len(fixed) > len(reading) else reading
        if (row["primaryNS"] < 180_000_000 or row["commitNS"] < row["contextNS"]
                or row.get("highlightedReading") != highlighted
                or row["candidates"][0] != surface or row.get("correctedReading") != fixed
                or row.get("correctionOffset") != offset or len(row["strokesNS"]) != len(reading)):
            raise ValueError(f"live conversion or reading display failed: {row}")
    print(len(changes), "corrected readings and", len(keep) + 1, "unchanged readings passed")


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
    for model in (STANDARD, CACHE / "Q8_0.gguf"):
        check_profile(model)
    check_flicks()
    check_invalid_word()
    long_reading = "あ" * 54
    row, = convert([{"id": "long", "reading": long_reading}], replay=True)
    if len(row["strokesNS"]) != len(long_reading) or row["commitNS"] < row["contextNS"]:
        raise ValueError("incomplete replay for a surface longer than a stored term")
    long_word, = convert([{"id": "long-reading", "reading": "とうきょう" * 27}])
    if (long_word["promptTokens"] <= 136 or long_word["generatedTokens"] < 27
            or not long_word["modelText"].startswith("東京")):
        raise ValueError("truncated long reading or missing prediction")
    check_scores()
    for args, payload in [
        ([DICTIONARY, CACHE / "missing.gguf"], '{"id":"a","reading":"あめ"}'),
        ([DICTIONARY, STANDARD], '{"id":"a","reading":""}'),
        ([DICTIONARY, STANDARD], "not JSON"),
    ]:
        bad = subprocess.run([BINARY, *args], input=payload, text=True, capture_output=True)
        if bad.returncode != 1 or bad.stdout:
            raise ValueError("invalid CLI request must fail without a prediction")
