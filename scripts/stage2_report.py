from collections import Counter, defaultdict
import json
from math import isclose
from pathlib import Path
import subprocess
import sys
import tempfile

import evaluate
from assets import digest


def _check(actual, expected, name):
    if isinstance(expected, dict):
        for key, value in expected.items():
            if key != "ci95":
                _check(actual[key], value, f"{name}.{key}")
        return
    if type(actual) is float and type(expected) is float:
        if isclose(actual, expected, rel_tol=1e-12):
            return
    if type(actual) is not type(expected) or actual != expected:
        raise ValueError(f"inconsistent {name}")


def _rescore(directory):
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp) / "points.json"
        subprocess.run([sys.executable, "-I", evaluate.fetch("score.py"), evaluate.fetch("items.jsonl"),
                        directory / "mck.jsonl", "--json", path],
                       check=True, stdout=subprocess.DEVNULL)
        points = json.loads(path.read_text(encoding="utf-8"))
    official = json.loads((directory / "mck-score.json").read_text(encoding="utf-8"))
    for key in ("genre", "set_genre"):
        if official[key].keys() != points[key].keys():
            raise ValueError(f"inconsistent mck-score.json.{key}")
    _check(official, points, "mck-score.json")
    return points


def _read_run(directory, mck, ajimee, weight):
    scores = json.loads((directory / "scores.json").read_text(encoding="utf-8"))
    if (scores["model"] != weight.name or scores.get("inputs") != evaluate.evaluation_inputs(weight)
            or scores["associations"] is not True or scores["greedy"] is not False):
        raise ValueError(f"evaluation inputs do not match {directory}, run the evaluation again")
    rows = [json.loads(line) for line in (directory / "results.jsonl").read_text(encoding="utf-8").splitlines()]
    ids = [x["id"] for x in mck] + [f"ajimee-{x['index']}" for x in ajimee]
    if (len(mck) != 931 or len(ajimee) != 200 or sum(bool(x["context_text"]) for x in ajimee) != 100
            or len(set(ids)) != len(ids)
            or [r["id"] for r in rows] != ids):
        raise ValueError(f"missing, duplicate or out-of-order IDs in {directory}")
    if scores.get("resultsSHA256") != digest(directory / "results.jsonl"):
        raise ValueError(f"inconsistent results in {directory}")
    for row in rows:
        evaluate.validate(row)
        candidates = row["candidates"]
        selected = 1 if row["modelText"] == candidates[0] else 2
        if (not isinstance(candidates, list) or row["modelText"] not in candidates[:2]
                or row["primary"] not in candidates[:selected + 1]):
            raise ValueError(f"inconsistent primary or model text at {row['id']}")
    mck_rows = rows[:len(mck)]
    with (directory / "mck.jsonl").open(encoding="utf-8") as stream:
        for row, line in zip(mck_rows, stream, strict=True):
            if json.loads(line) != {"id": row["id"], "candidates": row["candidates"]}:
                raise ValueError(f"inconsistent MCK prediction at {row['id']}")
    points = _rescore(directory)
    _check(scores, {
        "sets": points["set"]["value"], "sentences": points["overall"]["value"],
        "ajimee": evaluate.score_ajimee(ajimee, rows[len(mck):]),
        "outputs": len(rows), "tokens": sum(r["generatedTokens"] for r in rows),
        "maxCachedBytes": max(r["cachedBytes"] for r in rows),
    }, "scores.json")
    return scores, rows


def _group(sets, key):
    groups = defaultdict(list)
    for unit in sets:
        groups[unit[key]].append(unit)
    summary = {}
    for name, units in groups.items():
        failed = sum(bool(u["incorrectIds"]) for u in units)
        missed = sum(len(u["incorrectIds"]) for u in units)
        lower = sum(len(u["lowerCandidateIds"]) for u in units)
        summary[name] = {
            "sets": len(units), "failedSets": failed, "errorRate": failed / len(units),
            "failedSentences": missed, "lowerCandidate": lower, "missingCandidate": missed - lower,
            "primaryCorrect": sum(len(u["primaryCorrectIds"]) for u in units),
        }
    return dict(sorted(summary.items(), key=lambda pair: (-pair[1]["failedSets"], pair[0])))


def _summarize(scores, mck, rows):
    sets = {}
    for item, row in zip(mck, rows, strict=True):
        kind, = item["tags"] or ["同音異義語"]
        unit = sets.setdefault(item["set_id"], {
            "setId": item["set_id"], "genre": item["genre"], "type": kind,
            "itemIds": [], "incorrectIds": [], "primaryCorrectIds": [], "lowerCandidateIds": [],
        })
        if unit["genre"] != item["genre"] or unit["type"] != kind:
            raise ValueError(f"inconsistent set metadata at {item['id']}")
        unit["itemIds"].append(item["id"])
        if not evaluate.mck_match(item, row["candidates"][0]):
            unit["incorrectIds"].append(item["id"])
            if evaluate.mck_match(item, row["primary"]):
                unit["primaryCorrectIds"].append(item["id"])
            if any(evaluate.mck_match(item, text) for text in row["candidates"][1:]):
                unit["lowerCandidateIds"].append(item["id"])
    genres = _group(sets.values(), "genre")
    types = _group(sets.values(), "type")
    if len(genres) != 8 or any(g["sets"] != 50 for g in genres.values()):
        raise ValueError("expected eight MCK genres with 50 sets each")
    failures = [u for u in sets.values() if u["incorrectIds"]]
    counts = {"correctSets": len(sets) - len(failures),
              "correctSentences": len(mck) - sum(len(u["incorrectIds"]) for u in failures)}
    _check(scores, counts, "scores.json")
    return {
        **counts, "model": scores["model"], "inputs": scores["inputs"],
        "sentenceMacroAverage": scores["sentences"],
        "ajimee": scores["ajimee"]["withContext"] + scores["ajimee"]["withoutContext"],
        "ajimeeWithContext": scores["ajimee"]["withContext"],
        "ajimeeWithoutContext": scores["ajimee"]["withoutContext"],
        "genres": genres, "types": types, "priority": next(iter(types)) if failures else "",
        "failures": failures,
    }


def _markdown(report):
    lines = ["# MCK-Bench 400 の弱点分析", "",
             "同じ大問の全文で第1候補が正解なら大問正解とする。無印は同音異義語と仮分類した。",
             "誤答大問数の多い型から優先する。同数なら型名順。誤答率の分母は各分野・型の大問数。"]
    if "candidate" in report:
        delta = report["changes"]
        status = "合格" if report["accuracyPassed"] else "不合格"
        lines += ["", f"## CLI 精度判定　{status}", "",
                  f"更新候補の正解数の増減は MCK 大問 {delta['correctSets']:+d}、AJIMEE-Bench {delta['ajimee']:+d}。",
                  f"AJIMEE-Bench の内訳は文脈あり {delta['ajimeeWithContext']:+d}、"
                  f"文脈なし {delta['ajimeeWithoutContext']:+d}。",
                  "大問正解数が増え、8分野と AJIMEE-Bench の両区分で正解数が減らないことを求める。",
                  "実機での応答速度と常駐メモリ（phys_footprint 42 MB 以下）は別途確認する。", "",
                  "| 分野 | 大問正解数の増減 |", "| --- | ---: |"]
        lines.extend(f"| {g} | {n:+d} |" for g, n in delta["genres"].items())
        lines += ["", "| 型 | 誤答から正解 | 正解から誤答 | 大問正解数の増減 |", "| --- | ---: | ---: | ---: |"]
        for kind, counts in delta["types"].items():
            gained, lost = counts["gained"], counts["lost"]
            lines.append(f"| {kind} | {gained} | {lost} | {gained - lost:+d} |")
    for key, title in (("baseline", "Stage 1"), ("candidate", "更新候補")):
        if key not in report:
            continue
        run = report[key]
        lines += ["", f"## {title}", "",
                  f"MCK は大問 {run['correctSets']}/400（{run['correctSets']/400:.2%}）、文 {run['correctSentences']}/931 正解。"
                  f"文正解率の分野平均は {run['sentenceMacroAverage']:.2%}。",
                  f"AJIMEE-Bench は {run['ajimee']}/200 正解。文脈あり {run['ajimeeWithContext']}/100、"
                  f"文脈なし {run['ajimeeWithoutContext']}/100。", "",
                  (f"誤答{len(run['failures'])}大問のうち、{run['types'][run['priority']]['failedSets']}大問を占める"
                   f"{run['priority']}を最優先とする。" if run["priority"] else "全大問正解。"),
                  "右の4列は誤答文の件数。一次変換正解は、文脈補正で誤答に変わった文を示す。"]
        for field, label in (("types", "型"), ("genres", "分野")):
            lines += ["", f"| {label} | 誤答大問/全大問 | 誤答率 | 誤答文 | 一次変換正解 | 下位に正解あり | 正解候補なし |",
                      "| --- | ---: | ---: | ---: | ---: | ---: | ---: |"]
            for name, g in run[field].items():
                lines.append(f"| {name} | {g['failedSets']}/{g['sets']} | {g['errorRate']:.1%} | "
                             f"{g['failedSentences']} | {g['primaryCorrect']} | "
                             f"{g['lowerCandidate']} | {g['missingCandidate']} |")
    for key, title in (("baseline", "Stage 1"), ("candidate", "更新候補")):
        if key in report and report[key]["failures"]:
            lines += ["", f"## {title} の誤答大問", "", "| 大問 ID | 分野 | 型 | 全文 ID | 誤答文 ID |",
                      "| --- | --- | --- | --- | --- |"]
            for u in report[key]["failures"]:
                lines.append(f"| {u['setId']} | {u['genre']} | {u['type']} | "
                             f"{', '.join(u['itemIds'])} | {', '.join(u['incorrectIds'])} |")
    return "\n".join(lines) + "\n"


def analyze(baseline: Path, output: Path, mck: list[dict], ajimee: list[dict],
            candidate: tuple[Path, Path] | None = None, *, standard: Path = evaluate.STANDARD) -> dict:
    report = {"accuracyPassed": False}
    primary = None
    runs = [("baseline", baseline, standard)]
    if candidate is not None:
        runs.append(("candidate", *candidate))
    for key, directory, weight in runs:
        try:
            scores, rows = _read_run(directory, mck, ajimee, weight)
            current = [r["primary"] for r in rows]
            if primary is not None and primary != current:
                raise ValueError("primary conversions changed between runs")
            primary = current
            report[key] = _summarize(scores, mck, rows[:len(mck)])
        except (KeyError, IndexError, TypeError, AttributeError) as error:
            raise ValueError(f"malformed evaluation in {directory}") from error
    if candidate is not None:
        before, after = report["baseline"], report["candidate"]
        keys = ("correctSets", "correctSentences", "ajimee", "ajimeeWithContext", "ajimeeWithoutContext")
        changes = {k: after[k] - before[k] for k in keys}
        changes["genres"] = {g: group["failedSets"] - after["genres"][g]["failedSets"]
                             for g, group in before["genres"].items()}
        old = {u["setId"]: u["type"] for u in before["failures"]}
        new = {u["setId"]: u["type"] for u in after["failures"]}
        gained = Counter(old[k] for k in old.keys() - new.keys())
        lost = Counter(new[k] for k in new.keys() - old.keys())
        changes["types"] = {kind: {"gained": gained[kind], "lost": lost[kind]} for kind in before["types"]}
        report["changes"] = changes
        report["accuracyPassed"] = (changes["correctSets"] > 0
                                    and min(changes["ajimeeWithContext"], changes["ajimeeWithoutContext"]) >= 0
                                    and min(changes["genres"].values()) >= 0)
    output.mkdir(parents=True, exist_ok=True)
    (output / "analysis.md").write_text(_markdown(report), encoding="utf-8")
    (output / "analysis.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return report
