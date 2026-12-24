#!/usr/bin/env python3
"""Types the sets of scripts/fetch-accuracy-sets.py into Sugu's engines,
each case after the text before it, and prints how often the right text
comes first, how often it is on the first page (Chinese), and how often it
comes first when only 他/她/它, or kana for kanji, differ.

usage: measure-accuracy.py [--tool <dir>] [--data <dir>] [--sets <a,b>]
                           [--no-context] [--save <label>] [--against <label>]

--save keeps each case's result in .vendor/accuracy/results-<label>.json;
--against counts the cases that changed since a saved run. sugu-tool comes
from a release build: swift build -c release --product sugu-tool
--package-path Packages/SuguKit.
"""
import argparse
import collections
import concurrent.futures
import difflib
import json
import math
import os
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SETS = ROOT / ".vendor/accuracy"
MARKS = {"、": ",", "。": ".", "「": "[", "」": "]", "（": "(", "）": ")", "！": "!", "？": "?"}


def typed(text):
    """As the keys leave it: sugu-tool passes marks through as typed."""
    return "".join(MARKS.get(c, c) for c in text)


def alike(a, b, lang):
    if lang == "zh":
        return re.sub("[他她它]", "他", a) == re.sub("[他她它]", "他", b)
    kana = lambda t: bool(re.fullmatch(r"[ぁ-ゖー]*", t))
    for tag, i, j, x, y in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if tag != "equal" and not ((kana(a[i:j]) or kana(b[x:y])) and not re.search("[ァ-ヺA-Za-z0-9]", a[i:j] + b[x:y])):
            return False
    return True


def convert(tool, data, lang, cases, no_context):
    """Each case's shown text and first candidates, from parallel runs."""
    shards = max(1, min(8, (os.cpu_count() or 2) // 2))

    def run(shard):
        part = cases[shard::shards]
        with tempfile.NamedTemporaryFile("w", suffix=".tsv", delete=False) as file:
            for case in part:
                context = "" if no_context else re.sub(r"[\t\n\r]", "", case["context"])
                file.write(f"{context}\t{case['keys']}\n")
        command = [str(tool), "convert"] + (["--japanese", "--data", str(data)] if lang == "ja" else ["--data", str(data / "Chinese")]) + ["--cases", file.name]
        result = subprocess.run(command, capture_output=True, text=True)
        os.remove(file.name)
        if result.returncode != 0:
            sys.exit(result.stderr[-2000:])
        return [(part[int(line.split("\t")[0]) - 1], line.split("\t")[1:]) for line in result.stdout.splitlines()]

    with concurrent.futures.ThreadPoolExecutor(shards) as pool:
        return [row for rows in pool.map(run, range(shards)) for row in rows]


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--tool", type=pathlib.Path, default=ROOT / "Packages/SuguKit/.build/out/Products/Release")
    parser.add_argument("--data", type=pathlib.Path, default=ROOT / "Data")
    parser.add_argument("--sets", default="zh-public,zh-wiki,ja-wiki,ja-ajimee")
    parser.add_argument("--no-context", action="store_true")
    parser.add_argument("--save")
    parser.add_argument("--against")
    arguments = parser.parse_args()
    tool = arguments.tool / "sugu-tool" if arguments.tool.is_dir() else arguments.tool
    saved = {}
    for name in arguments.sets.split(","):
        path = SETS / f"{name}.json"
        if not path.exists():
            sys.exit(f"no {path}: run scripts/fetch-accuracy-sets.py")
        lang = name[:2]
        results = convert(tool, arguments.data, lang, json.loads(path.read_text()), arguments.no_context)
        groups = collections.defaultdict(list)
        saved[name] = {}
        for case, got in results:
            gold = [typed(g) for g in case["gold"]]
            shown, candidates = typed(got[0]), [typed(c) for c in got[1:]]
            first = shown in gold
            row = (first, first or any(g in candidates for g in gold), first or any(alike(shown, g, lang) for g in gold))
            groups[case["group"]].append(row)
            groups["all"].append(row)
            saved[name][case["id"]] = [first, got[0]]
        print(f"{name} ({'他/她/它' if lang == 'zh' else 'kana or kanji'} alike in the last column)")
        for group in sorted(groups, key=lambda g: (g != "all", g)):
            rows = groups[group]
            page = f"  on the page {sum(r[1] for r in rows) / len(rows):6.1%}" if lang == "zh" else ""
            print(f"  {group:28} {len(rows):6}  first {sum(r[0] for r in rows) / len(rows):6.1%}{page}  alike {sum(r[2] for r in rows) / len(rows):6.1%}")
        if arguments.against:
            before = json.loads((SETS / f"results-{arguments.against}.json").read_text()).get(name, {})
            better = sum(saved[name][i][0] and not before[i][0] for i in saved[name] if i in before)
            worse = sum(before[i][0] and not saved[name][i][0] for i in saved[name] if i in before)
            n = better + worse
            p = min(1.0, 2 * sum(math.comb(n, k) for k in range(min(better, worse) + 1)) / 2 ** n) if n else 1.0
            print(f"  against {arguments.against}: {better} right that were not, {worse} the other way round (sign test p = {p:.3f})")
    if arguments.save:
        (SETS / f"results-{arguments.save}.json").write_text(json.dumps(saved, ensure_ascii=False))


if __name__ == "__main__":
    main()
