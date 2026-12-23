#!/usr/bin/env python3
"""Regenerates scripts/data/names-zh.tsv.gz and names-ja.tsv.gz: names, titles
and new words people are looking up, for the Chinese and Japanese engines.

What is looked up comes from Wikimedia's hourly page views (CC0): one evening
hour in East Asia for each of the last WEEKS weeks. The words are the labels
Wikidata (CC0) gives those articles, never text of the articles. Japanese
readings are Wikidata's too, and SudachiDict's (Apache-2.0).

None of these can be pinned for as long as Sugu's data is built, so the
extracts are tracked, and this script is run by hand when refreshing them for
a release. It needs nothing but Python's standard library.

usage: refresh-names.py [--cache <dir>] [--until <yyyy-mm-dd>] [--out <dir>]

Columns, Chinese: word as written, views, "h" for a person's name or "-".
Columns, Japanese: word, reading in hiragana, views, "h" or "-".
"""
import argparse
import collections
import concurrent.futures
import csv
import datetime
import gzip
import hashlib
import io
import os
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import zipfile

ENDPOINT = "https://qlever.dev/api/wikidata"
VIEWS = "https://dumps.wikimedia.org/other/pageviews/{0:%Y}/{0:%Y-%m}/pageviews-{0:%Y%m%d}-130000.gz"
WEEKS = 26
# dumps.wikimedia.org allows three connections at a time.
CONNECTIONS = 3
SUDACHI_VERSION = "20261015"
SUDACHI = "https://sudachi.s3.ap-northeast-1.amazonaws.com/sudachidict-raw/v1/{}/{}_lex.zip"
SUDACHI_SHA256 = {
    "small": "981b78cdc532ce058b34c76cd9acd3c9a6c771cc0ce528d7de92424b21172125",
    "core": "e9ac06222f0ce401a0fef9b129e61e93d59e3ff395a1b037f498962ee5b8ad8b",
    "notcore": "16072d75abe6a048947aacbcecfe1ab65a200965a9f1ddb7ceab366348fa21f2",
}
PREFIXES = """PREFIX schema: <http://schema.org/>
PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>
PREFIX wdt: <http://www.wikidata.org/prop/direct/>
PREFIX wd: <http://www.wikidata.org/entity/>
"""
# As each region writes a name: 特朗普 and 川普 are both typed.
CHINESE = ["zh", "zh-hans", "zh-cn", "zh-hant", "zh-tw", "zh-hk"]
# Views in all sampled hours below which a word is left out.
LEAST_VIEWS = {"zh": 6, "ja": 12}
HAN = re.compile(r"^[\u3400-\u4dbf\u4e00-\u9fff]+$")
KANJI = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff々]")
JAPANESE = re.compile(r"^[\u3041-\u30ff\u3400-\u4dbf\u4e00-\u9fff々〆ヶ]+$")
KANA = re.compile(r"^[ぁ-ゖー]+$")
# Pages about pages, not words anyone types.
LISTS = re.compile(r"(列表|年表|一覧|の登場人物|消歧义|消歧義|曖昧さ回避|訃報.*|(\d|[一二三四五六七八九十])+[月年日])$")

# Nothing a slip of the keys should bring up. The engines' own dictionaries
# have the ordinary words among these.
EXPLICIT = re.compile(
    r"性交(?!流)|口交(?!流)|肛交|射精|潮吹|[颜顔顏]射|淫|[强強輪轮屍獣獸][姦奸]|乱伦|亂倫|近親相姦|色情|情色|[三3A][級级]?片|"
    # Not 同性愛 and the like, nor 山陰道, ウェセックス or エセックス.
    r"(?<![同両两雙双異异无無全泛])性[愛爱]|(?<!山)[阴陰][茎莖道唇部]|(?<![ェエサ])セックス|"
    r"膣|勃起|自慰|乳房|睾丸|肛[門门]|精液|裸照|痴漢|[売卖賣]春|[卖賣]淫|援助交[際际]|風俗嬢|[巨爆]乳|オナニー"
)


# Wikidata gives some items the reading of something else: a wrestler's own
# name, or 大船駅 without its 駅. A reading has to say the name's own kana, but
# for these, and its ending where that has few readings.
KANA_SOUNDS = {
    "は": "[はわ]", "へ": "[へえ]", "を": "[をお]", "づ": "[づず]", "ぢ": "[ぢじ]", "ゐ": "[ゐい]", "ゑ": "[ゑえ]",
    "が": "[がか]", "け": "[けかがこ]", "ゖ": "[けかがこ]", "ゕ": "[かが]", "つ": "[つっ]", "っ": "[つっん]",
    "ゔ": ".{1,2}", "ー": "[ーあいうえお]?", "ゝ": ".", "ゞ": ".", "・": "",
}
ENDINGS = {"駅": "えき", "学校": "がっこう", "大学": "だいがく", "氏": "し|じ", "市": "し|いち"}

# What an article calls something that happened to the person it begins with.
ABOUT = re.compile(
    r"(案|事件|[騒騷]動|之死|死去|逝世|[丑醜][闻聞]|疑惑|[风風]波|[争爭][议議]|派系|崇拜|反[应應]|[负負]面[称稱]呼|女性説|影武者説|"
    r"影[视視]作品|(同名|首[张張])[专專][辑輯]|作品列表)$"
)


def request(url, accept=None, timeout=120):
    headers = {"User-Agent": "dictionary-build/1.0"}
    if accept:
        headers["Accept"] = accept
    for attempt in range(5):
        try:
            return urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=timeout).read()
        except urllib.error.HTTPError as error:
            if error.code == 404:
                raise
            wait = int(error.headers.get("retry-after") or 5 * (attempt + 1))
        except OSError as error:
            wait = 5 * (attempt + 1)
        print("retrying in", wait, "s:", url[:90], file=sys.stderr)
        time.sleep(wait)
    sys.exit("failed after 5 attempts: " + url[:200])


def cached(cache, name, make):
    path = os.path.join(cache, name)
    if not os.path.exists(path):
        data = make()
        with open(path + ".partial", "wb") as out:
            out.write(data)
        os.replace(path + ".partial", path)
    return path


# Views


def views_of_hour(day):
    """The hour's views of Chinese and Japanese pages, as project, title, views."""
    totals = collections.Counter()
    with gzip.open(io.BytesIO(request(VIEWS.format(day))), "rt", encoding="utf-8", errors="replace") as lines:
        for line in lines:
            # The projects are in order, and these two are near the end.
            if not line.startswith(("zh ", "zh.m ", "ja ", "ja.m ")):
                continue
            project, title, count = line.split(" ")[:3]
            # "-" stands for requests without a title, not for the minus sign.
            if ":" not in title and title != "-":
                totals[project[:2] + "\t" + title.replace("_", " ")] += int(count)
    text = "".join(f"{key}\t{count}\n" for key, count in sorted(totals.items()))
    return gzip.compress(text.encode("utf-8"), 6, mtime=0)


def views(cache, until):
    days = [until - datetime.timedelta(weeks=week) for week in range(WEEKS)]
    with concurrent.futures.ThreadPoolExecutor(CONNECTIONS) as pool:
        paths = list(pool.map(lambda day: cached(cache, f"views-{day:%Y%m%d}.tsv.gz", lambda: views_of_hour(day)), days))
    totals = {"zh": collections.Counter(), "ja": collections.Counter()}
    for path in paths:
        with gzip.open(path, "rt", encoding="utf-8") as lines:
            for line in lines:
                project, title, count = line.rstrip("\n").split("\t")
                if title != "-":
                    totals[project][title] += int(count)
    return totals


# Wikidata


def query(cache, name, select, body):
    def make():
        data = request(ENDPOINT + "?" + urllib.parse.urlencode({"query": PREFIXES + f"SELECT {select} WHERE {{ {body} }}"}), "text/tab-separated-values")
        # A result cut short would quietly shrink the extract.
        if not data.endswith(b"\n") or b"timed out" in data[-300:] or data.count(b"\n") < 1000:
            sys.exit(f"{name}: incomplete result")
        return data

    with open(cached(cache, name + ".tsv", make), encoding="utf-8") as lines:
        next(lines)
        for line in lines:
            yield line.rstrip("\n").split("\t")


def literal(text):
    return unicodedata.normalize("NFC", text[1:text.rfind('"')].replace('\\"', '"').replace("\\\\", "\\"))


def articles(cache, wiki, languages):
    """Each article's title and the labels of its item."""
    on_wiki = f"?a schema:about ?i ; schema:isPartOf <https://{wiki}.wikipedia.org/> . "
    title = {}
    for item, address in query(cache, f"articles-{wiki}", "?i ?a", on_wiki):
        page = urllib.parse.unquote(address[1:-1].split("/wiki/", 1)[1]).replace("_", " ")
        if ":" not in page:
            title[item] = page
    labels = collections.defaultdict(set)
    for language in languages:
        for item, label in query(cache, f"labels-{wiki}-{language}", "?i ?l", on_wiki + f'?i rdfs:label ?l . FILTER(LANG(?l)="{language}")'):
            if item in title:
                labels[item].add(literal(label))
    people = {row[0] for row in query(cache, f"people-{wiki}", "?i", on_wiki + "?i wdt:P31 wd:Q5 .")}
    return title, labels, people


def bare(title):
    """A title without what tells it from others of its name."""
    return re.sub(r" ?[(（][^()（）]*[)）]$", "", title)


def about_people(words, people):
    """Words that are someone's name and what happened to them: whoever types
    the name should not be offered the rest, and can type it after the name."""
    people = {name for name in people if len(name) >= 3}
    return {word for word in words if word not in people and ABOUT.search(word) and any(word[:length] in people for length in range(3, len(word)))}


# Chinese


def chinese(cache, totals):
    title, labels, people = articles(cache, "zh", CHINESE)
    words = {}

    def add(word, count, person):
        if 2 <= len(word) <= 12 and HAN.match(word) and not LISTS.search(word) and not EXPLICIT.search(word):
            before = words.get(word, (0, False))
            words[word] = (max(before[0], count), before[1] or person)

    for item, page in title.items():
        # A page is also looked up by what its redirects call it, which are
        # its labels in the other regions more often than not.
        names = labels[item] | {bare(page)}
        count = totals[page] + sum(totals[name] for name in names if name != page)
        if count < LEAST_VIEWS["zh"]:
            continue
        for name in names:
            add(name, count, item in people)
            # Foreign names are typed by their parts: 泰勒·斯威夫特.
            if "·" in name:
                for part in name.split("·"):
                    add(part, count // 2, False)
    for word in about_people(words, (word for word, (_, person) in words.items() if person)):
        del words[word]
    return sorted((word, str(count), "h" if person else "-") for word, (count, person) in words.items() if count >= LEAST_VIEWS["zh"])


# Japanese


def hiragana(text):
    text = re.sub(r"[ 　・＝=]", "", unicodedata.normalize("NFKC", text))
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)


def says(reading, name):
    """Whether this can be how the name is read."""
    for ending, sounds in ENDINGS.items():
        if name.endswith(ending) and not re.search(f"({sounds})$", reading):
            return False
    pattern = "".join(".{1,6}" if KANJI.match(c) or c == "〆" else KANA_SOUNDS.get(c, c) for c in hiragana(name))
    return re.fullmatch(pattern, reading) is not None


def wikidata_readings(cache):
    """By label; the readings Wikidata gives most items of that name first."""
    counts = collections.defaultdict(collections.Counter)
    for row in query(cache, "readings-ja", "?i ?l ?k", '?i wdt:P1814 ?k ; rdfs:label ?l . FILTER(LANG(?l)="ja")'):
        reading = hiragana(literal(row[2]))
        if KANA.match(reading):
            counts[literal(row[1])][reading] += 1
    return counts


def sudachi_readings(cache):
    readings = collections.defaultdict(list)
    for name, checksum in SUDACHI_SHA256.items():
        path = cached(cache, f"sudachi-{SUDACHI_VERSION}-{name}.zip", lambda: request(SUDACHI.format(SUDACHI_VERSION, name), timeout=300))
        with open(path, "rb") as file:
            found = hashlib.sha256(file.read()).hexdigest()
        if found != checksum:
            sys.exit(f"SudachiDict {name}: checksum {found}")
        with zipfile.ZipFile(path) as archive, archive.open(f"{name}_lex.csv") as raw:
            rows = csv.reader(io.TextIOWrapper(raw, encoding="utf-8", newline=""))
            column = {name: index for index, name in enumerate(next(rows))}
            index, headword, kind, reading, cost = (column[name] for name in ("IndexForm", "Headword", "POS1", "ReadingForm", "Cost"))
            for row in rows:
                if row[kind] == "名詞":
                    readings[row[headword] or row[index]].append((int(row[cost]), hiragana(row[reading])))
    return {word: [reading for _, reading in sorted(found) if KANA.match(reading)] for word, found in readings.items()}


def japanese(cache, totals):
    title, labels, people = articles(cache, "ja", ["ja"])
    from_wikidata, from_sudachi = wikidata_readings(cache), sudachi_readings(cache)
    words = {}
    for item, page in title.items():
        for name in labels[item] | {bare(page)}:
            count = totals[page] + (totals[name] if name != page else 0)
            # Without a kanji the kana typed says it all.
            if count < LEAST_VIEWS["ja"] or not 2 <= len(name) <= 20 or not JAPANESE.match(name) or not KANJI.search(name):
                continue
            if LISTS.search(name) or EXPLICIT.search(name):
                continue
            # Both, as Wikidata has 豊臣秀長 only as とよとみのひでなが.
            readings = {reading for reading, _ in from_wikidata.get(name, collections.Counter()).most_common(1)} | set(from_sudachi.get(name, [])[:1])
            for reading in filter(lambda reading: says(reading, name), readings):
                before = words.get((name, reading), (0, False))
                words[(name, reading)] = (max(before[0], count), before[1] or item in people)
    dropped = about_people({name for name, _ in words}, (name for (name, _), (_, person) in words.items() if person))
    words = {key: value for key, value in words.items() if key[0] not in dropped}
    return sorted((word, reading, str(count), "h" if person else "-") for (word, reading), (count, person) in words.items())


def write(path, rows):
    # No timestamp, so the same rows give the same bytes.
    with open(path, "wb") as raw, gzip.GzipFile(filename="", mode="wb", compresslevel=9, fileobj=raw, mtime=0) as out:
        out.write("".join("\t".join(row) + "\n" for row in rows).encode("utf-8"))
    print(os.path.basename(path), len(rows), "words,", os.path.getsize(path), "bytes")


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache", default=os.path.join(root, ".vendor", "names"))
    parser.add_argument("--out", default=os.path.join(root, "scripts", "data"))
    # Views come out some hours late.
    parser.add_argument("--until", type=datetime.date.fromisoformat, default=datetime.date.today() - datetime.timedelta(days=2))
    arguments = parser.parse_args()
    os.makedirs(arguments.cache, exist_ok=True)
    os.makedirs(arguments.out, exist_ok=True)
    totals = views(arguments.cache, arguments.until)
    write(os.path.join(arguments.out, "names-zh.tsv.gz"), chinese(arguments.cache, totals["zh"]))
    write(os.path.join(arguments.out, "names-ja.tsv.gz"), japanese(arguments.cache, totals["ja"]))


main()
