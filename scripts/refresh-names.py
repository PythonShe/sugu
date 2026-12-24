#!/usr/bin/env python3
"""Regenerates scripts/data/names-zh.tsv.xz and names-ja.tsv.xz: names, titles
and new words people are looking up, for the Chinese and Japanese engines.

What is looked up comes from Wikimedia's hourly page views (CC0): one evening
hour in East Asia for each of the last WEEKS weeks. The words are the labels
Wikidata (CC0) gives those articles, never text of the articles. Japanese
readings are Wikidata's too, and SudachiDict's (Apache-2.0); names neither
reads are read the way their English label spells them, or their parts are read.
Chinese words that no article is about come from what Weibo and Zhihu listed as
trending each day (github.com/justjavac, MIT): the words in it that the
dictionary lacks, never whole headlines about someone.

None of these can be pinned for as long as Sugu's data is built, so the
extracts are tracked, and this script is run by hand when refreshing them for
a release. It needs scripts/fetch-data.sh to have run, for the words the
Chinese dictionary has, and otherwise only Python's standard library.

usage: refresh-names.py [--cache <dir>] [--until <yyyy-mm-dd>] [--out <dir>]

Columns, Chinese: word as written, views, "h" for a person's name or "-".
Columns, Japanese: word, reading in hiragana or nothing when the word is its
own, views, "h" or "-". Views are rounded, for smaller files.
"""
import argparse
import collections
import concurrent.futures
import csv
import datetime
import functools
import gzip
import hashlib
import io
import json
import lzma
import math
import multiprocessing
import os
import re
import struct
import sys
import tarfile
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENDPOINT = "https://qlever.dev/api/wikidata"
VIEWS = "https://dumps.wikimedia.org/other/pageviews/{0:%Y}/{0:%Y-%m}/pageviews-{0:%Y%m%d}-130000.gz"
WEEKS = 26
# dumps.wikimedia.org allows three connections at a time.
CONNECTIONS = 3
SUDACHI_VERSION = "20261015"
SUDACHI = "https://sudachi.s3.ap-northeast-1.amazonaws.com/sudachidict-raw/v1/{}/{}_lex.zip"
AZOOKEY = "Sources/KanaKanjiConverterModuleWithDefaultDictionary/azooKey_dictionary_storage/Dictionary/louds"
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
# Views in all sampled hours below which a word is left out. In Chinese none
# is: whoever is in the news tomorrow has an article nobody reads today.
LEAST_VIEWS = {"zh": 0, "ja": 1}
# From here on the dot of a title made of everyday words is worth typing:
# スター・ウォーズ, but not クリスマス・イブ.
WELL_KNOWN = 500
TRENDING = {"weibo-trending-hot-search": "title", "zhihu-trending-top-search": "real_query"}
# 妳 is Traditional for 你, and would stand before it.
HAN = re.compile(r"^(?!.*妳)[\u3400-\u4dbf\u4e00-\u9fff]+$")
KANJI = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff々]")
JAPANESE = re.compile(r"^[\u3041-\u30ff\u3400-\u4dbf\u4e00-\u9fff々〆ヶ0-9A-Za-z＝=&!?！？。、☆★♡♪〜～-]+$")
KANA = re.compile(r"^[ぁ-ゖー]+$")
# Pages about pages, not words anyone types.
LISTS = re.compile(r"(列表|年表|一覧|の登場人物|消歧义|消歧義|曖昧さ回避|訃報.*|(\d|[一二三四五六七八九十])+[月年日])$")

# Nothing a slip of the keys should bring up. The engines' own dictionaries
# have the ordinary words among these.
EXPLICIT = re.compile(
    r"性交(?!流)|口交(?!流)|肛交|射精|潮吹|[颜顔顏]射|淫|[强強輪轮屍獣獸][姦奸]|乱伦|亂倫|近親相姦|色情|情色|[三3A][級级]?片|"
    # Not 同性愛 and the like, nor 山陰道, ウェセックス or エセックス.
    r"(?<![同両两雙双異异无無全泛])性[愛爱]|(?<!山)[阴陰][茎莖道唇部]|(?<![ェエサ])セックス|"
    r"膣|勃起|自慰|まんこ|ちんこ|ちんぽ|おっぱい|乳房|睾丸|肛[門门]|精液|裸照|痴漢|[売卖賣]春|[卖賣]淫|援助交[際际]|風俗嬢|[巨爆]乳|オナニー"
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


def cached(cache, name, make, lasts=math.inf):
    """The file of that name, made again when it is `lasts` days old."""
    path = os.path.join(cache, name)
    if not os.path.exists(path) or time.time() - os.path.getmtime(path) > lasts * 86400:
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


def fetch_views(cache, until):
    days = [until - datetime.timedelta(weeks=week) for week in range(WEEKS)]
    with concurrent.futures.ThreadPoolExecutor(CONNECTIONS) as pool:
        return list(pool.map(lambda day: cached(cache, f"views-{day:%Y%m%d}.tsv.gz", lambda: views_of_hour(day)), days))


def views(cache, until, language):
    totals = collections.Counter()
    for path in fetch_views(cache, until):
        with gzip.open(path, "rt", encoding="utf-8") as lines:
            for line in lines:
                project, title, count = line.rstrip("\n").split("\t")
                if project == language and title != "-":
                    totals[title] += int(count)
    return totals


# Wikidata


def query(cache, name, select, body):
    def make():
        data = request(ENDPOINT + "?" + urllib.parse.urlencode({"query": PREFIXES + f"SELECT {select} WHERE {{ {body} }}"}), "text/tab-separated-values")
        # A result cut short would quietly shrink the extract.
        if not data.endswith(b"\n") or b"timed out" in data[-300:] or data.count(b"\n") < 1000:
            sys.exit(f"{name}: incomplete result")
        return data

    with open(cached(cache, name + ".tsv", make, lasts=7), encoding="utf-8") as lines:
        next(lines)
        for line in lines:
            yield line.rstrip("\n").split("\t")


def literal(text):
    return unicodedata.normalize("NFC", text[1:text.rfind('"')].replace('\\"', '"').replace("\\\\", "\\"))


ON_WIKI = "?a schema:about ?i ; schema:isPartOf <https://{}.wikipedia.org/> . "


def articles(cache, wiki, languages):
    """Each article's title and the labels of its item."""
    on_wiki = ON_WIKI.format(wiki)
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


def main_part(title):
    """A title without its subtitle and marks: 終幕のロンド of 終幕のロンド -もう二度と-."""
    return re.split(r"[〜～~:：―—！!？?。、，,;；「『《（(\[【\s-]", title, maxsplit=1)[0]


# Chinese


# What a string of a headline begins or ends with when it was cut out of a phrase.
LOOSE = set("的了是在有不被将已称同致发曝为与和对向从让把也都还又就才只再很太更最会能可要想说到给跟者方岁万个名次号月日年届集期场位条只件天米元分秒点时吨斤例起"
            "遭获系于等中上下里外内或及其该这那此某每各几多后前地得着过吗吧呢啊谈晒因")
# Headlines' words about what befell someone.
GRIM = re.compile(r"案|遗体|遇害|身亡|死|杀|尸|虐|坠楼|家暴|性侵|猥亵|遗孀|出轨|离婚|情人|被捕|被拘|涉嫌|黑粉|塌房|癌|患|确诊|艾滋|骗|诈|溺|拐|偷税|吸毒|裸")
RUN = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff]+")
LONGEST = 8


def headlines(cache, name, key):
    """What a site listed as trending, with the first and last day it did."""
    def make():
        days = {}
        with tarfile.open(fileobj=io.BytesIO(request(f"https://codeload.github.com/justjavac/{name}/tar.gz/HEAD", timeout=600))) as archive:
            for member in archive:
                day = re.search(r"/raw/(\d{4}-\d\d-\d\d)\.json$", member.name)
                if day:
                    for row in json.load(archive.extractfile(member)):
                        text = re.sub(r"\s", " ", row.get(key) or "").strip()
                        first, last = days.get(text, (day[1], day[1]))
                        days[text] = (min(first, day[1]), max(last, day[1]))
        return gzip.compress("".join(f"{text}\t{first}\t{last}\n" for text, (first, last) in sorted(days.items())).encode("utf-8"), 6, mtime=0)

    with gzip.open(cached(cache, name + ".tsv.gz", make, lasts=7), "rt", encoding="utf-8") as lines:
        for line in lines:
            yield line.rstrip("\n").split("\t")


def simplifier(vendor):
    table = {}
    with open(os.path.join(vendor, "opencc", "TSCharacters.txt"), encoding="utf-8") as lines:
        for line in lines:
            columns = line.rstrip("\n").split("\t")
            if len(columns) == 2 and len(columns[0]) == 1:
                table[ord(columns[0])] = columns[1].split(" ")[0]
    return lambda text: text.translate(table)


def dictionary(vendor):
    """The words of rime-wanxiang, which Sugu's dictionary is made of."""
    words = {}
    for table in ("zi", "jichu", "duoyin", "diming", "mingren", "yiren"):
        with open(os.path.join(vendor, "wanxiang", "dicts", table + ".dict.yaml"), encoding="utf-8") as lines:
            for line in lines:
                columns = line.rstrip("\n").split("\t")
                if len(columns) > 2 and columns[2].isdigit():
                    words[columns[0]] = max(words.get(columns[0], 1), int(columns[2]))
    return words


def trending(cache, vendor, until, names):
    """Words and phrases of the headlines, and how often they were in one of
    late: strings that hold together, stand free on both sides, and are not
    cut out of a word or phrase."""
    simplified = simplifier(vendor)
    known = dictionary(vendor)
    ours, people = {}, set()
    for word, (count, person) in names.items():
        word = simplified(word)
        ours[word] = max(ours.get(word, 0), count)
        if person and len(word) >= 3:
            people.add(word)
    costs = {word: int(30 * math.sqrt(count)) for word, count in ours.items() if count}
    for word, weight in known.items():
        costs[word] = max(costs.get(word, 1), weight)
    total = math.log(sum(costs.values()))
    costs = {word: total - math.log(max(1, weight)) for word, weight in costs.items()}

    def cuts(text):
        best, back = [0] + [math.inf] * len(text), [0] * (len(text) + 1)
        for start in range(len(text)):
            for end in range(start + 1, min(len(text), start + LONGEST) + 1):
                cost = best[start] + costs.get(text[start:end], 25 if end == start + 1 else math.inf)
                if cost < best[end]:
                    best[end], back[end] = cost, start
        found, end = {len(text)}, len(text)
        while end:
            end = back[end]
            found.add(end)
        return found

    # A headline tells of the day it was listed: half as much a year on.
    runs, recent = collections.Counter(), collections.Counter()
    for name, key in TRENDING.items():
        for text, first, _ in headlines(cache, name, key):
            day = datetime.date.fromisoformat(first)
            if day > until:
                continue
            text = simplified(text)
            for run in RUN.finditer(text):
                # Letters and numbers before 岁男孩 tell that it is not whole.
                beside = tuple("0" if side.isascii() and side.isalnum() else "" for side in (text[run.start() - 1:run.start()], text[run.end():run.end() + 1]))
                runs[(run[0],) + beside] += 1
                recent[(run[0],) + beside] += 0.5 ** ((until - day).days / 365)
    counts = collections.Counter()
    for (run, _, _), count in runs.items():
        for start in range(len(run)):
            for end in range(start + 1, min(len(run), start + LONGEST) + 1):
                counts[run[start:end]] += count
    characters = sum(count for text, count in counts.items() if len(text) == 1)
    frequent = {text for text, count in counts.items() if len(text) >= 2 and count >= 4}
    beside = collections.defaultdict(lambda: (collections.Counter(), collections.Counter()))
    whole, late = collections.Counter(), collections.Counter()
    for number, ((run, left, right), count) in enumerate(runs.items()):
        edges, weight = cuts(run), recent[(run, left, right)]
        for start in range(len(run)):
            for end in range(start + 2, min(len(run), start + LONGEST) + 1):
                text = run[start:end]
                if text in frequent:
                    before, after = beside[text]
                    before[run[start - 1] if start else left or -number] += count
                    after[run[end] if end < len(run) else right or -number] += count
                    late[text] += weight
                    if start in edges and end in edges:
                        whole[text] += count

    def freedom(sides):
        total = sum(sides.values())
        return -sum(count / total * math.log(count / total) for count in sides.values())

    found = {}
    for text in frequent:
        cohesion = min(math.log(counts[text] * characters / (counts[text[:cut]] * counts[text[cut:]])) for cut in range(1, len(text)))
        if cohesion < 2.5 or min(map(freedom, beside[text])) < 1.2 or whole[text] < 0.6 * counts[text] or EXPLICIT.search(text):
            continue
        if text not in known and text not in ours:
            edges = sorted(cuts(text))
            parts = [text[start:end] for start, end in zip(edges, edges[1:])]
            if (parts[0] in LOOSE or parts[-1] in LOOSE) or GRIM.search(text):
                continue
            # Words in a row are worth having when many headlines have them,
            # and names in a row are not one of anything.
            loose = sum(len(part) == 1 for part in parts)
            if (loose == 0 or loose == 1 and len(parts) > 2) and (counts[text] < 20 or any(part in people for part in parts)):
                continue
        found[text] = late[text]
    return found


def chinese(cache, vendor, until, totals):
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
            elif not HAN.match(name):
                # 蜘蛛人：無家日, 2026年亞洲運動會
                for part in re.split(r"[^0-9A-Za-z\u3400-\u4dbf\u4e00-\u9fff]+", re.sub(r"^\d+年", "", name)):
                    if len(part) >= 3:
                        add(part, count // 2, False)
    for word in about_people(words, (word for word, (_, person) in words.items() if person)):
        del words[word]
    for word, count in trending(cache, vendor, until, words).items():
        before = words.get(word, (0, False))
        words[word] = (before[0] + round(4 * count), before[1])
    return sorted((word, rounded(count), "h" if person else "-") for word, (count, person) in words.items())


# Japanese


HIRAGANA = {code: code - 0x60 for code in range(ord("ァ"), ord("ヶ") + 1)} | dict.fromkeys(map(ord, " 　・＝="))


def hiragana(text):
    return unicodedata.normalize("NFKC", text).translate(HIRAGANA)


def says(reading, name):
    """Whether this can be how the name is read."""
    for ending, sounds in ENDINGS.items():
        if name.endswith(ending) and not re.search(f"({sounds})$", reading):
            return False
    pattern = "".join(".{1,6}" if KANJI.match(c) or c == "〆" else ".{1,12}" if c.isascii() else KANA_SOUNDS.get(c, re.escape(c)) for c in spoken(name))
    return re.fullmatch(pattern, reading) is not None


def spoken(name):
    """In hiragana, without the marks nobody types."""
    return re.sub(r"[^ぁ-ゖー\u3400-\u4dbf\u4e00-\u9fff々〆0-9A-Za-z]", "", hiragana(name))


def wikidata_readings(cache):
    """By label; the readings Wikidata gives most items of that name first."""
    counts = collections.defaultdict(collections.Counter)
    for row in query(cache, "readings-ja", "?i ?l ?k", '?i wdt:P1814 ?k ; rdfs:label ?l . FILTER(LANG(?l)="ja")'):
        reading = hiragana(literal(row[2]))
        if KANA.match(reading):
            counts[literal(row[1])][reading] += 1
    return counts


def sudachi(cache):
    """SudachiDict's nouns with their readings, and its surnames and given
    names with how many entries have each."""
    nouns = collections.defaultdict(list)
    people = {"姓": collections.defaultdict(collections.Counter), "名": collections.defaultdict(collections.Counter)}
    for name, checksum in SUDACHI_SHA256.items():
        path = cached(cache, f"sudachi-{SUDACHI_VERSION}-{name}.zip", lambda: request(SUDACHI.format(SUDACHI_VERSION, name), timeout=300))
        with open(path, "rb") as file:
            found = hashlib.sha256(file.read()).hexdigest()
        if found != checksum:
            sys.exit(f"SudachiDict {name}: checksum {found}")
        with zipfile.ZipFile(path) as archive, archive.open(f"{name}_lex.csv") as raw:
            rows = csv.reader(io.TextIOWrapper(raw, encoding="utf-8", newline=""))
            column = {name: index for index, name in enumerate(next(rows))}
            index, headword, kind, third, fourth, spelling, cost = (column[name] for name in ("IndexForm", "Headword", "POS1", "POS3", "POS4", "ReadingForm", "Cost"))
            for row in rows:
                if row[kind] != "名詞":
                    continue
                word, reading = row[headword] or row[index], hiragana(row[spelling])
                if KANA.match(reading):
                    nouns[word].append((int(row[cost]), reading))
                    if row[third] == "人名" and row[fourth] in people:
                        people[row[fourth]][word][reading] += 1
    return {word: [reading for _, reading in sorted(found)] for word, found in nouns.items()}, people["姓"], people["名"]


def azookey(vendor):
    """The dictionary names are added to: each word's likeliest reading, with
    its log probability, and all its words with their readings."""
    words, entries = {}, set()
    folder = os.path.join(vendor, "AzooKeyKanaKanjiConverter", AZOOKEY)
    for file in sorted(os.listdir(folder)):
        if not file.endswith(".loudstxt3"):
            continue
        with open(os.path.join(folder, file), "rb") as raw:
            data = raw.read()
        # Offsets of the entries; each has its rows' numbers, the kana, and
        # the words, nothing for one that is the kana.
        count, = struct.unpack_from("<H", data)
        offsets = struct.unpack_from(f"<{count}I", data, 2) + (len(data),)
        for start, end in zip(offsets, offsets[1:]):
            rows, = struct.unpack_from("<H", data, start)
            kana, *spellings = data[start + 2 + 10 * rows:end].decode("utf-8").split("\t")
            reading = hiragana(kana)
            for row, word in enumerate(spellings[:rows]):
                value, = struct.unpack_from("<f", data, start + 2 + 10 * row + 6)
                entries.add((word or kana, reading))
                if (value, reading) > max((-25, ""), words.get(word or kana, (-math.inf, ""))):
                    words[word or kana] = (value, reading)
    if len(entries) < 400_000:
        sys.exit("AzooKey: incomplete dictionary")
    # What it lacks, or reads as a word of its own.
    for body in "都道府県市区町村":
        words[body + "立"] = (-12, {"都": "と", "道": "どう", "府": "ふ", "県": "けん", "市": "し", "区": "く", "町": "ちょう", "村": "そん"}[body] + "りつ")
    return words, entries


ROMAJI = dict(zip("あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをがぎぐげござじずぜぞだぢづでどばびぶべぼぱぴぷぺぽ",
                  "a i u e o ka ki ku ke ko sa shi su se so ta chi tsu te to na ni nu ne no ha hi fu he ho ma mi mu me mo ya yu yo ra ri ru re ro wa o "
                  "ga gi gu ge go za ji zu ze zo da ji zu de do ba bi bu be bo pa pi pu pe po".split()))


def spelled(text):
    """Romaji without what is written now one way, now another: long vowels,
    and n before b, m and p."""
    text = "".join(c for c in unicodedata.normalize("NFKD", text.lower()) if "a" <= c <= "z")
    return re.sub(r"m(?=[bmp])", "n", re.sub(r"uu", "u", re.sub(r"o(u|o|h(?![aiueo]))", "o", text)))


@functools.lru_cache(None)
def romanized(kana):
    out, index = "", 0
    while index < len(kana):
        c, after = kana[index], kana[index + 1:index + 2]
        if after and after in "ゃゅょ" and c in ROMAJI:
            out += ROMAJI[c][:-1] + ("" if c in "しちじぢ" else "y") + {"ゃ": "a", "ゅ": "u", "ょ": "o"}[after]
            index += 1
        elif c == "っ":
            out += ROMAJI.get(after, "t")[0]
        elif c == "ん":
            out += "n"
        elif c != "ー":
            out += ROMAJI.get(c, "?")
        index += 1
    return spelled(out)


def likeliest(counts, limit):
    """The largest, on a tie the same on every run."""
    return sorted(counts.items(), key=lambda pair: (-pair[1], pair[0]))[:limit]


class Readings:
    """How Japanese names are read, by those whose reading is known."""

    def __init__(self, cache, vendor, names):
        self.wikidata = wikidata_readings(cache)
        self.nouns, self.surnames, self.given = sudachi(cache)
        self.words, self.known = azookey(vendor)
        for name in names:
            for reading in self.of(name):
                split = [(first, second) for cut in range(1, len(name)) for first, second in [(name[:cut], name[cut:])] if first in self.surnames]
                for first, second in split:
                    for start in self.surnames[first]:
                        if reading.startswith(start) and len(reading) > len(start) and says(reading[len(start):], second):
                            self.surnames[first][start] += 2
                            self.given[second][reading[len(start):]] += 2
        self.usual = collections.defaultdict(collections.Counter)
        for found in self.given.values():
            for reading, count in found.items():
                self.usual[romanized(reading)][reading] += count

    def has_parts(self, name):
        """Whether a name in parts, クリスマス・イブ, is only words AzooKey has:
        it writes them as most people do, without the dot."""
        parts = name.split("・")
        return len(parts) > 1 and all((part, spoken(part)) in self.known for part in parts)

    def of(self, name):
        """As the sources have it."""
        # Both, as Wikidata has 豊臣秀長 only as とよとみのひでなが.
        readings = {reading for reading, _ in self.wikidata.get(name, collections.Counter()).most_common(1)} | set(self.nouns.get(name, [])[:1])
        return {reading for reading in readings if says(reading, name)}

    def of_person(self, name, english):
        """As the English label spells it, or the two likeliest without one."""
        english = re.sub(r"\(.*?\)|,.*", "", english or "").split()
        spellings = [tuple(map(spelled, order)) for order in (english[::-1], english)] if len(english) == 2 else None
        found = collections.Counter()
        for cut in range(1, len(name)):
            first, second = name[:cut], name[cut:]
            starts = self.surnames.get(first) or ({} if KANJI.search(first) else {hiragana(first): 1})
            ends = self.given.get(second) or ({} if KANJI.search(second) else {hiragana(second): 1})
            for start, count in starts.items():
                if spellings and not any(romanized(start) == surname for surname, _ in spellings):
                    continue
                rest = ends
                if spellings:
                    given = next(given for surname, given in spellings if romanized(start) == surname)
                    rest = {end: many for end, many in ends.items() if romanized(end) == given}
                    # 乃愛 as のあ, though no other is known to be read so.
                    if not rest and KANJI.search(second) and self.usual.get(given):
                        rest = {end: 0.01 for end, _ in likeliest(self.usual[given], 1) if says(end, second)}
                for end, many in rest.items():
                    found[start + end] = max(found[start + end], count * many / sum(starts.values()) ** 0.5)
        best = likeliest(found, 2)
        return {reading for reading, share in best[:1 if spellings else 2] if share >= best[0][1] / 4}

    def of_words(self, name):
        """Word by word; numbers stay as they are typed."""
        text, out = spoken(name), ""
        for number, words in re.findall(r"(\d*)([^\d]*)", text):
            out += number
            for counter, reading in COUNTERS.items():
                if number and words.startswith(counter):
                    out, words = out + reading, words[len(counter):]
                    break
            best = [(0, "")] + [None] * len(words)
            for start in range(len(words)):
                if best[start] is None:
                    continue
                for end in range(start + 1, min(len(words), start + 10) + 1):
                    piece = words[start:end]
                    value, reading = self.words.get(piece) or ((-14, piece) if end == start + 1 and KANA.match(piece) else (None, ""))
                    # Each word costs something, so that long ones win.
                    if reading and (best[end] is None or best[start][0] + 6 - value < best[end][0]):
                        best[end] = (best[start][0] + 6 - value, best[start][1] + reading)
            if best[-1] is None:
                return set()
            out += best[-1][1]
        return {out.replace("ゖ", "が")}


# Years, sessions and roads: 2008年北京オリンピック, 第95回…, 県道33号.
NUMBERED = re.compile(r"\d年|第\d|[都道府県]道\d")
COUNTERS = {"世紀": "せいき", "世": "せい", "号": "ごう", "年": "ねん", "時間": "じかん", "時": "じ", "番": "ばん", "回": "かい", "度": "ど", "組": "くみ", "代": "だい", "歳": "さい",
            "系": "けい", "話": "わ", "丁目": "ちょうめ", "名城": "めいじょう", "期": "き", "部": "ぶ", "巻": "かん", "章": "しょう", "式": "しき", "型": "がた", "形": "がた", "人": "にん"}


def japanese(cache, vendor, until, totals):
    title, labels, people = articles(cache, "ja", ["ja"])
    english = {row[0]: literal(row[1]) for row in query(cache, "labels-ja-en", "?i ?l", ON_WIKI.format("ja") + '?i rdfs:label ?l . FILTER(LANG(?l)="en")')}
    readings = Readings(cache, vendor, {bare(title[item]) for item in people if item in title})
    words = {}

    def add(name, found, count, person):
        for reading in found:
            before = words.get((name, reading), (0, False))
            words[(name, reading)] = (max(before[0], count), before[1] or person)

    for item, page in title.items():
        person = item in people
        for label in labels[item] | {bare(page)}:
            count = totals[page] + (totals[label] if label != page else 0)
            if count < LEAST_VIEWS["ja"]:
                continue
            for name in {label, main_part(label)}:
                if not 2 <= len(name) <= 24 or not JAPANESE.match(name) or not re.search(r"[ぁ-ヺ\u3400-\u9fff]", name) or LISTS.search(name) or EXPLICIT.search(name):
                    continue
                if name != label and len(name) < 3:
                    continue
                if re.search("[0-9A-Za-z]", spoken(name)):
                    if count >= 12 and not NUMBERED.search(name):
                        add(name, readings.of(name) | (readings.of_words(name) if not re.search("[A-Za-z]", spoken(name)) else set()), count, person)
                elif KANJI.search(name):
                    found = readings.of(name)
                    # A person's name is never read by the words in it.
                    if not found and person:
                        found = readings.of_person(name, english.get(item))
                    elif not found:
                        found = readings.of_words(name)
                    add(name, found, count, person)
                # Hiragana says it all, unless it is what someone is called.
                elif (re.search("[ァ-ヺ]", name) or person and len(name) >= 4) and (person or count >= WELL_KNOWN or not readings.has_parts(name)):
                    add(name, {spoken(name)}, count, person)
    dropped = about_people({name for name, _ in words}, (name for (name, _), (_, person) in words.items() if person))
    return sorted((word, "" if reading == spoken(word) else reading, rounded(count), "h" if person else "-") for (word, reading), (count, person) in words.items()
                  if word not in dropped and (count >= 12 or (word, reading) not in readings.known))


def rounded(count):
    """To two digits."""
    return str(count if count < 100 else int(float(f"{count:.1e}")))


def write(path, rows):
    with lzma.open(path, "wb", preset=9 | lzma.PRESET_EXTREME) as out:
        out.write("".join("\t".join(row) + "\n" for row in rows).encode("utf-8"))
    print(os.path.basename(path), len(rows), "words,", os.path.getsize(path), "bytes")


def extract(language, arguments):
    vendor = os.path.join(ROOT, ".vendor")
    make = {"zh": chinese, "ja": japanese}[language]
    write(os.path.join(arguments.out, f"names-{language}.tsv.xz"), make(arguments.cache, vendor, arguments.until, views(arguments.cache, arguments.until, language)))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache", default=os.path.join(ROOT, ".vendor", "names"))
    parser.add_argument("--out", default=os.path.join(ROOT, "scripts", "data"))
    # Views come out some hours late.
    parser.add_argument("--until", type=datetime.date.fromisoformat, default=datetime.date.today() - datetime.timedelta(days=2))
    arguments = parser.parse_args()
    os.makedirs(arguments.cache, exist_ok=True)
    os.makedirs(arguments.out, exist_ok=True)
    fetch_views(arguments.cache, arguments.until)
    both = [multiprocessing.Process(target=extract, args=(language, arguments)) for language in ("zh", "ja")]
    for process in both:
        process.start()
    for process in both:
        process.join()
    if any(process.exitcode for process in both):
        sys.exit("failed")


if __name__ == "__main__":
    main()
