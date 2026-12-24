#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["sudachipy==0.7.0", "sudachidict-full==20261015", "fugashi==1.5.2", "unidic-lite==1.0.8", "pypinyin==0.56.0"]
# ///
"""Builds the sets scripts/measure-accuracy.py types into Sugu, in
.vendor/accuracy. None is bundled or tracked.

- zh-public: the MetasequoiaIME project's sentences-ctx-v1, 14,868 Chinese
  cases from government documents of September and October 2026 and three
  dialogue sets, typed in full, by initials or mixed, most after the text
  before them. Pinned in versions.sh.
- ja-ajimee: AJIMEE-Bench, 200 Japanese cases from Wikipedia, half after the
  text before them, each with every acceptable spelling. Those with marks
  typed by a key sequence (『』・…) are left out. Pinned in versions.sh.
- zh-wiki, ja-wiki: clauses of articles Wikipedia gained between --since and
  --until, after the text before them in the article. Text written after a
  model was trained is the only fair test of it, so these are made afresh;
  Wikipedia lists new articles for 30 days. Chinese is read by pypinyin and
  made Simplified with OpenCC's tables; a Japanese reading is kept only when
  Sudachi and UniDic agree on it.

usage: fetch-accuracy-sets.py [--since yyyy-mm-dd --until yyyy-mm-dd]

Each set is a JSON list of {id, gold: [spellings], context, keys}. The
articles fetched are kept in .vendor/accuracy/articles-<lang>.jsonl and used
again while they are there.
"""
import argparse
import gzip
import hashlib
import json
import pathlib
import random
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / ".vendor/accuracy"
AGENT = {"User-Agent": "accuracy-set-builder/1.0 (test sets, low volume)"}
PINS = dict(re.findall(r"^([A-Z0-9_]+)=(\S+)$", (ROOT / "scripts/versions.sh").read_text(), re.M))


def download(url, sha256):
    with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=120) as response:
        data = response.read()
    if hashlib.sha256(data).hexdigest() != sha256:
        sys.exit(f"checksum mismatch: {url}")
    return data


def public_chinese():
    base = f"https://raw.githubusercontent.com/metasequoiaime/chinese-ime-lm/{PINS['ACCURACY_MSIME_REF']}/eval/sentences-ctx-v1/"
    rows = [json.loads(line) for line in gzip.decompress(download(base + "sampled.jsonl.gz", PINS["ACCURACY_MSIME_SHA256"])).decode().splitlines()]
    return [{"id": row["id"], "group": f"{row['level']} {row['style']}{' after text' if row['context'] else ''}",
             "gold": [row["gold"]], "context": row["context"], "keys": row["input"]} for row in rows]


KANA = dict(zip("あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをがぎぐげござじずぜぞだぢづでどばびぶべぼぱぴぷぺぽぁぃぅぇぉゔゎ",
                "a i u e o ka ki ku ke ko sa si su se so ta ti tu te to na ni nu ne no ha hi hu he ho ma mi mu me mo ya yu yo ra ri ru re ro wa wo ga gi gu ge go za zi zu ze zo da di du de do ba bi bu be bo pa pi pu pe po xa xi xu xe xo vu xwa".split()))
MARKS = {"、": ",", "。": ".", "「": "[", "」": "]", "（": "(", "）": ")", "！": "!", "？": "?"}


def hiragana(text):
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)


def romaji(kana):
    """Keys that type the kana, or None."""
    keys, i = "", 0
    while i < len(kana):
        c, after = kana[i], kana[i + 1] if i + 1 < len(kana) else ""
        if after and after in "ゃゅょ" and c in KANA and KANA[c].endswith("i"):
            keys += KANA[c][:-1] + "y" + {"ゃ": "a", "ゅ": "u", "ょ": "o"}[after]
            i += 2
            continue
        if c == "っ": keys += "xtu"
        elif c == "ん": keys += "nn"
        elif c == "ー": keys += "ー"
        elif c in "ゃゅょ": keys += {"ゃ": "xya", "ゅ": "xyu", "ょ": "xyo"}[c]
        elif c in KANA: keys += KANA[c]
        elif c in MARKS: keys += MARKS[c]
        else: return None
        i += 1
    return keys


def public_japanese():
    url = f"https://raw.githubusercontent.com/ensan-hcl/AJIMEE-Bench/{PINS['ACCURACY_AJIMEE_REF']}/JWTD_v2/v1/evaluation_items.json"
    cases = []
    for item in json.loads(download(url, PINS["ACCURACY_AJIMEE_SHA256"])):
        keys = romaji(hiragana(item["input"]))
        if keys:
            cases.append({"id": "aj-" + item["index"], "group": "after text" if item["context_text"] else "alone",
                          "gold": item["expected_output"], "context": item["context_text"], "keys": keys})
    return cases


def api(lang, **parameters):
    parameters.update(format="json", formatversion="2", maxlag="5")
    url = f"https://{lang}.wikipedia.org/w/api.php?" + urllib.parse.urlencode(parameters)
    for attempt in range(8):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=90) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            time.sleep(int(error.headers.get("Retry-After") or 0) or 10 * (attempt + 1))
        except OSError:
            time.sleep(10 * (attempt + 1))
    sys.exit(f"{lang}.wikipedia.org keeps refusing")


def articles(lang, since, until):
    """New articles of 2,500 bytes or more, not by bots, as wikitext."""
    cache = OUT / f"articles-{lang}.jsonl"
    if cache.exists():
        return [json.loads(line) for line in cache.open()]
    found, more = [], {}
    while True:
        result = api(lang, action="query", list="recentchanges", rctype="new", rcnamespace=0, rcshow="!bot|!redirect",
                     rcprop="title|ids|timestamp|sizes", rcstart=f"{until}T00:00:00Z", rcend=f"{since}T00:00:00Z", rclimit=500, **more)
        found += [change for change in result["query"]["recentchanges"] if change.get("newlen", 0) >= 2500]
        if "continue" not in result:
            break
        more = result["continue"]
        time.sleep(2)
    pages = []
    for start in range(0, len(found), 50):
        result = api(lang, action="query", prop="revisions", rvprop="ids|timestamp|content", rvslots="main",
                     pageids="|".join(str(change["pageid"]) for change in found[start:start + 50]))
        for page in result["query"]["pages"]:
            revision = (page.get("revisions") or [{}])[0]
            text = revision.get("slots", {}).get("main", {}).get("content")
            if text:
                pages.append({"pageid": page["pageid"], "title": page["title"], "revid": revision["revid"], "timestamp": revision["timestamp"], "wikitext": text})
        time.sleep(3)
    cache.write_text("".join(json.dumps(page, ensure_ascii=False) + "\n" for page in pages))
    return pages


def prose(wikitext, lang):
    """The article's paragraphs as plain text."""
    w = re.sub(r"<!--.*?-->", "", wikitext, flags=re.S)
    w = re.sub(r"<ref[^>]*/>", "", w)
    w = re.sub(r"<ref[^>]*>.*?</ref>", "", w, flags=re.S)
    w = re.sub(r"<(gallery|math|timeline|score|syntaxhighlight|pre|code|poem)[^>]*>.*?</\1>", "", w, flags=re.S | re.I)
    for _ in range(12):
        unwrapped = re.sub(r"\{\{[^{}]*\}\}", "", w)
        if unwrapped == w:
            break
        w = unwrapped
    w = re.sub(r"\{\|.*?\|\}", "", w, flags=re.S)
    w = re.sub(r"\[\[(?:File|Image|ファイル|画像|Category|カテゴリ|文件|檔案|档案|图像|圖像|分类|分類)\s*:[^\[\]]*(?:\[\[[^\[\]]*\]\][^\[\]]*)*\]\]", "", w, flags=re.I)
    w = re.sub(r"\[\[[^\[\]|]*\|([^\[\]]*)\]\]", r"\1", w)
    w = re.sub(r"\[\[([^\[\]]*)\]\]", r"\1", w)
    w = re.sub(r"\[https?://[^\s\]]+\s*([^\]]*)\]", r"\1", w)
    w = re.sub(r"'{2,}", "", w)
    w = re.sub(r"<[^>]+>", "", w)
    w = w.replace("&nbsp;", " ")
    if lang == "zh":
        def variant(match):
            text = match.group(1)
            if re.search(r"zh-[a-z]+\s*:", text):
                forms = dict((a.strip(), b.strip()) for a, b in re.findall(r"(zh-[a-z]+)\s*:([^;]*)", text))
                return forms.get("zh-cn") or forms.get("zh-hans") or forms.get("zh-sg") or next(iter(forms.values()), "")
            return text.split("|")[-1]
        w = re.sub(r"-\{([^{}]*)\}-", variant, w)
    return "\n".join(line.strip() for line in w.split("\n") if line.strip() and not re.match(r"^[=*#:;|!{}\[]", line.strip()))


class Simplified:
    """OpenCC's Traditional to Simplified tables, longest match first."""

    def __init__(self):
        self.table = {}
        for name in ("TSCharacters.txt", "TSPhrases.txt"):
            for line in (ROOT / ".vendor/opencc" / name).open():
                parts = line.rstrip("\n").split("\t")
                if len(parts) == 2:
                    self.table[parts[0]] = parts[1].split()[0]
        self.longest = max(map(len, self.table))

    def __call__(self, text):
        out, i = [], 0
        while i < len(text):
            for length in range(min(self.longest, len(text) - i), 0, -1):
                if text[i:i + length] in self.table:
                    out.append(self.table[text[i:i + length]])
                    i += length
                    break
            else:
                out.append(text[i])
                i += 1
        return "".join(out)


def chinese_syllables():
    """Toneless syllables the dictionary reads, but not the interjections n, m, hm and ng."""
    found = set()
    for line in (ROOT / ".vendor/wanxiang/dicts/zi.dict.yaml").open():
        parts = line.split("\t")
        if len(parts) >= 2 and re.fullmatch(r"[\u4e00-\u9fff]", parts[0]):
            for reading in parts[1].split():
                plain = "".join(c for c in unicodedata.normalize("NFD", reading.replace("ü", "v")) if not unicodedata.combining(c)).lower()
                if re.fullmatch("[a-z]+", plain):
                    found.add(plain)
    return found - {"n", "m", "hm", "ng"}


def wiki_set(lang, since, until):
    edge = r"0-9A-Za-z０-９Ａ-Ｚａ-ｚ"
    if lang == "ja":
        from sudachipy import dictionary, tokenizer
        import fugashi
        sudachi, unidic = dictionary.Dictionary(dict="full").tokenizer(mode=tokenizer.Tokenizer.SplitMode.C), fugashi.Tagger()
        word = "\u3041-\u3096\u30a1-\u30fa\u4e00-\u9fff々ー〆ヶ"
        clause = re.compile(f"(?<![{edge}\u3041-\u30ff\u4e00-\u9fff々ー〆ヶ])[{word}]{{5,22}}(?![{edge}\u3041-\u30ff\u4e00-\u9fff々ー〆ヶ])")

        # A clause in kana alone says little about conversion.
        wanted = re.compile(r"[\u4e00-\u9fff]")

        def keys(text):
            a = hiragana("".join(m.reading_form() for m in sudachi.tokenize(text)))
            b = hiragana("".join(getattr(w.feature, "kana", None) or "?" for w in unidic(text)))
            return romaji(a) if a == b and re.fullmatch(r"[ぁ-ゖー]+", a) else None
        simplified = None
    else:
        from pypinyin import Style, lazy_pinyin
        syllables, simplified, wanted = chinese_syllables(), Simplified(), re.compile(".")
        clause = re.compile(f"(?<![{edge}\u4e00-\u9fff“”‘’「」『』《》（）()])[\u4e00-\u9fff]{{4,16}}(?![{edge}\u4e00-\u9fff“”‘’「」『』《》（）()])")

        def keys(text):
            read = lazy_pinyin(text, style=Style.NORMAL, v_to_u=False, errors="ignore")
            return "".join(read) if len(read) == len(text) and all(s in syllables for s in read) else None
    rng, cases, seen = random.Random(20261224), [], set()
    for page in sorted(articles(lang, since, until), key=lambda page: page["pageid"]):
        text = prose(page["wikitext"], lang)
        if simplified:
            text = simplified(text)
        text = re.sub(r"[ \u3000]*\n+[ \u3000]*", "\n", text)
        found = []
        for line in text.split("\n"):
            if len(line) >= 30 and line[-1] in "。．.！？!?":
                at = text.find(line)
                found += [(at + m.start(), m.group()) for m in clause.finditer(line) if wanted.search(m.group())]
        rng.shuffle(found)
        taken = 0
        for at, words in found:
            if words in seen or taken == 3:
                continue
            typed = keys(words)
            if not typed:
                continue
            seen.add(words)
            taken += 1
            cases.append({"id": f"{page['pageid']}-{page['revid']}-{at}", "group": "after text", "gold": [words],
                          "context": re.sub(r"\s", "", text[:at])[-200:], "keys": typed})
    rng.shuffle(cases)
    return cases[:3000]


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--since")
    parser.add_argument("--until")
    arguments = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    made = {"zh-public": public_chinese(), "ja-ajimee": public_japanese()}
    if arguments.since and arguments.until:
        made["zh-wiki"] = wiki_set("zh", arguments.since, arguments.until)
        made["ja-wiki"] = wiki_set("ja", arguments.since, arguments.until)
        (OUT / "wiki-window.txt").write_text(f"{arguments.since} {arguments.until}\n")
    for name, cases in made.items():
        (OUT / f"{name}.json").write_text(json.dumps(cases, ensure_ascii=False))
        print(f"{name}: {len(cases)} cases")


if __name__ == "__main__":
    main()
