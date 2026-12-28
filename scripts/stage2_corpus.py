from collections import Counter, defaultdict
from pathlib import Path
import re
import unicodedata

from assets import SOURCES as BASE_SOURCES, digest
from evaluate import jsonl
from stage2_sources import CORPUS, SOURCES, inputs


KANA = re.compile("[ぁ-ゖ][ぁ-ゖー]*")
SURFACE = re.compile("[ぁ-ゖァ-ヶー一-龯々]+")
FIELDS = {"source", "sentence", "left", "reading", "surface", "candidates", "category"}
CATEGORIES = {"homophone", "compound", "segmentation", "kana"}


def _normalize(text):
    chars = unicodedata.normalize("NFKD", text).casefold()
    letters = (c for c in chars if c in "\u3099\u309a" or c.isalnum() and c not in "\u115f\u1160")
    hiragana = "".join(chr(ord(c) - 96) if "ァ" <= c <= "ヶ" or c == "ヽ" else c for c in letters)
    return unicodedata.normalize("NFC", hiragana)


def _clean(text):
    return isinstance(text, str) and text and all(
        unicodedata.category(c)[0] not in "CMZ" and c not in "<>＜＞\u115f\u1160\u3164\uffa0"
        for c in text
    )


def _forms(left, reading, choices):
    yield left
    yield reading
    yield left + reading
    for choice in choices:
        yield choice
        yield left + choice
        yield reading + choice
        yield left + reading + choice


def _benchmark_texts(mck, ajimee):
    if not mck or not ajimee:
        raise ValueError("missing benchmark")
    mck_texts, ajimee_texts = set(), set()
    for x in mck:
        mck_texts.update(_forms(x["context"], x["reading"], x["answers"]))
        mck_texts.update(x.get("set_words", ()))
        mck_texts.add(x.get("seed_word", ""))
    for x in ajimee:
        ajimee_texts.update(_forms(x["context_text"], x["input"], x["expected_output"]))
        ajimee_texts.update(x.get("splitted_input_for_limited_input_length", ()))
        ajimee_texts.add(x.get("original_text", ""))
    return {"mck": mck_texts, "ajimee": ajimee_texts}


def _exclusion(blocked):
    words = {_normalize(s) for s in blocked if s} - {""}
    sixgrams = {w[i:i + 6] for w in words for i in range(len(w) - 5)}
    blocked_spans = sixgrams | {w for w in words if 2 <= len(w) < 6}

    def overlaps(text):
        value = _normalize(text)
        return value in words or any(value[i:i + n] in blocked_spans
                                     for n in range(2, 7) for i in range(len(value) - n + 1))
    return overlaps


def _units(tokens, label):
    start = 0
    for i, token in enumerate(tokens):
        if i and label + "=B" in token[-1]:
            yield tokens[start:i]
            start = i
    yield tokens[start:]


def _reading(unit):
    parts = []
    long_forms = set()
    for fields in unit:
        form = fields[1]
        info = fields[-1].partition("UnidicInfo=")[2].partition("|")[0].split(",")
        if len(info) != 10 or form != info[2] or not SURFACE.fullmatch(form):
            return
        literal = _normalize(form)
        if KANA.fullmatch(literal):
            parts.append(literal)
        elif form == info[3]:
            if not re.fullmatch("[ァ-ヶー]+", info[7]):
                return
            parts.append(_normalize(info[7]))
        else:
            pronunciation = info[4]
            if not re.fullmatch("[ァ-ヶ]+", pronunciation):
                return
            parts.append(_normalize(pronunciation))
        if len(unit) > 1:
            if not re.fullmatch("[ァ-ヶー]+", info[8]):
                return
            long_forms.add(_normalize(info[8]))
    reading = "".join(parts)
    if not all(KANA.fullmatch(p) for p in parts):
        return
    if len(unit) > 1 and long_forms != {reading}:
        return
    return reading, form == info[3]


def _spans(tokens):
    start = 0
    for phrase in _units(tokens, "BunsetuBILabel"):
        end = start + sum(len(t[1]) for t in phrase)
        stop = start
        reading = ""
        boundaries = []
        compound = False
        for unit in _units(phrase, "LUWBILabel"):
            if not reading and not any(t[3] in {"NOUN", "VERB", "ADJ", "ADV", "PROPN", "PRON"}
                                       for t in unit):
                break
            part = _reading(unit)
            if not part:
                break
            reading += part[0]
            boundaries.append(len(reading))
            compound |= len(unit) > 1
            stop += sum(len(t[1]) for t in unit)
            if stop == end or len(boundaries) == 1:
                if part[1] and 2 <= len(reading) <= 20:
                    yield start, stop, reading, tuple(boundaries), compound
        start = end


def _category(reading, alternatives):
    if len({b for _, b, _ in alternatives}) > 1:
        return "segmentation"
    if any(compound for _, _, compound in alternatives):
        return "compound"
    forms = {_normalize(r["surface"]) for r, _, _ in alternatives}
    if len(forms) == 2 and reading in forms:
        return "kana"
    return "homophone"


def extract(source: Path, mck: list[dict], ajimee: list[dict]) -> tuple[list[dict], dict]:
    overlaps = _exclusion(set.union(*_benchmark_texts(mck, ajimee).values()))
    groups = defaultdict(list)
    stats = Counter(excludedSentences=0, excludedSpans=0, excludedContrasts=0)
    for block in source.read_text(encoding="utf-8").strip().split("\n\n"):
        if not block:
            continue
        stats["sentences"] += 1
        lines = block.splitlines()
        sid = next((line[12:] for line in lines if line.startswith("# sent_id = ")), "")
        sentence = next((line[9:] for line in lines if line.startswith("# text = ")), "")
        tokens = [line.split("\t") for line in lines if not line.startswith("#")]
        if (not sid or not _clean(sentence)
                or any(len(t) != 10 for t in tokens) or "".join(t[1] for t in tokens) != sentence):
            stats["unaligned"] += 1
            continue
        if overlaps(sentence):
            stats["excludedSentences"] += 1
            continue
        for a, b, reading, boundaries, compound in _spans(tokens):
            left, surface = sentence[max(0, a - 40):a], sentence[a:b]
            if not _normalize(left):
                continue
            if any(map(overlaps, _forms(left, reading, [surface]))):
                stats["excludedSpans"] += 1
                continue
            row = dict(source=f"{sid}:{a}-{b}", sentence=sentence, left=left,
                       reading=reading, surface=surface)
            groups[reading].append((row, boundaries, compound))

    rows = []
    for reading, group in sorted(groups.items()):
        candidates = {row["surface"] for row, _, _ in group}
        if not 2 <= len(candidates) <= 6 or len(set(map(_normalize, candidates))) != len(candidates):
            continue
        contexts = {}
        for entry in group:
            left = entry[0]["left"]
            if any(map(overlaps, _forms(left, reading, candidates))):
                stats["excludedContrasts"] += 1
                continue
            key = _normalize(left)
            previous = contexts.setdefault(key, entry)
            if previous and previous[0]["surface"] != entry[0]["surface"]:
                contexts[key] = None
        examples = [entry for entry in contexts.values() if entry]
        choices = sorted({r["surface"] for r, _, _ in examples})
        if len(choices) >= 2:
            category = _category(reading, examples)
            rows.extend(dict(r, candidates=choices, category=category) for r, _, _ in examples)
    return rows, {**stats, **audit(rows, mck, ajimee)}


def audit(rows: list[dict], mck: list[dict], ajimee: list[dict]) -> dict:
    if not isinstance(rows, list) or not rows:
        raise ValueError("empty corpus")
    checks = {name: _exclusion(texts) for name, texts in _benchmark_texts(mck, ajimee).items()}
    overlap = dict.fromkeys(checks, 0)
    sources, contexts, contrasts = set(), set(), {}
    support = defaultdict(set)
    for row in rows:
        if not isinstance(row, dict) or row.keys() != FIELDS:
            raise ValueError("invalid corpus fields")
        choices = row["candidates"]
        if not isinstance(choices, list) or not 2 <= len(choices) <= 6:
            raise ValueError("invalid candidate count")
        for text in [*choices, *(row[k] for k in FIELDS - {"candidates"})]:
            if not _clean(text):
                raise ValueError("invalid corpus text")
        left, reading, sentence = row["left"], row["reading"], row["sentence"]
        source, surface = row["source"], row["surface"]
        location = re.fullmatch(r"train-s[1-9][0-9]*:([1-9][0-9]*)-([1-9][0-9]*)", source)
        if not location or row["category"] not in CATEGORIES:
            raise ValueError("invalid source or category")
        a, b = map(int, location.groups())
        if (b > len(sentence) or sentence[a:b] != surface or left != sentence[max(0, a - 40):a]
                or not _normalize(left) or not KANA.fullmatch(reading) or not 2 <= len(reading) <= 20):
            raise ValueError("invalid example span")
        normalized = set(map(_normalize, choices))
        if (surface not in choices or choices != sorted(choices) or len(normalized) != len(choices)
                or not all(SURFACE.fullmatch(c) for c in choices)
                or any(KANA.fullmatch(c) and c != reading for c in normalized)):
            raise ValueError("invalid contrast")
        context = (_normalize(left), reading)
        if source in sources or context in contexts:
            raise ValueError("duplicate source or input")
        sources.add(source)
        contexts.add(context)
        support[reading].add(surface)
        pair = (choices, row["category"])
        if contrasts.setdefault(reading, pair) != pair:
            raise ValueError("inconsistent contrast")
        for name, overlaps in checks.items():
            if overlaps(sentence) or any(map(overlaps, _forms(left, reading, choices))):
                overlap[name] += 1
    if any(overlap.values()):
        raise ValueError(f"benchmark overlap: mck={overlap['mck']}, ajimee={overlap['ajimee']}")
    for reading, (choices, _) in contrasts.items():
        if set(choices) != support[reading]:
            raise ValueError(f"unsupported spelling for {reading}")
    return {"rows": len(rows), "readings": len(contrasts),
            "categories": dict(Counter(r["category"] for r in rows)),
            "overlap": overlap}


def corpus(output: Path, mck: list[dict], ajimee: list[dict]):
    rows, stats = extract(inputs("corpus") / CORPUS, mck, ajimee)
    path = output / "corpus.jsonl"
    jsonl(path, rows)
    stats["sha256"] = digest(path)
    stats["inputs"] = {
        name: BASE_SOURCES[name][1] for name in ("items.jsonl", "evaluation_items.json")
    } | {CORPUS: SOURCES["corpus"][1][CORPUS]}
    return rows, stats
