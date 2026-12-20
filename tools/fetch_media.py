"""Pictures and descriptions for the web launcher, matched to its titles; all of it stays on this PC (web/media/, git-ignored).

    python tools/fetch_media.py pictures      from downloads/pictures/repo (below) to web/media/pictures/
    python tools/fetch_media.py wikipedia     article introductions to web/media/wikipedia.json
    add --report to only list what would be matched

The pictures are the screenshots of the Complete BBC Micro Games Archive, from its GitHub project (the web site asks robots to stay away):
    git clone --depth 1 --filter=blob:none --no-checkout https://github.com/stardot/bbcmicro.co.uk.git downloads/pictures/repo
    cd downloads/pictures/repo; MSYS_NO_PATHCONV=1 git sparse-checkout set --no-cone /web/gameimg/screenshots/; git read-tree -mu HEAD
A title without a sure match gets no picture: better none than another game's. One can be added on the title's page.
"""
import argparse
import collections
import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, os.path.join(ROOT, "web"))
import library

SHOTS = os.path.join(ROOT, "downloads", "pictures", "repo", "web", "gameimg", "screenshots")
MEDIA = os.path.join(ROOT, "web", "media")
ROMAN = {"ii": "2", "iii": "3", "iv": "4", "vi": "6", "vii": "7", "viii": "8"}


def key(s):
    s = re.sub(r"^(Myst )?Adv \d+ |^Questprobe \d+ ", "", s)          # the index numbers the Adventure International series
    s = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", s).replace("&", " and ").replace("'", "").lower()
    words = re.findall(r"[a-z]+|[0-9]+", re.sub(r"\(.*?\)|-electron\b|\bmaster version\b", " ", s))
    if words[:1] == ["the"] and len(words) > 1:
        words = words[1:]
    return "".join(ROMAN.get(w, w) for w in words if w != "and")


# the same publisher under two names
ALIKE = ({"acornsoft", "superior", "superioracornsoft", "blueribbon"}, {"micropower", "programpower"}, {"alternative", "alternativesoftware", "summit"},
         {"virgin", "virgingames"}, {"mastertronic", "bulldog", "mad"}, {"usgold", "ocean", "imagine"}, {"beebug", "beebugsoft"},
         {"blueribbon", "mrm"}, {"af", "anf"}, {"bobord", "techsoft"}, {"cynoble", "merrybuild"}, {"audiogenic", "icon"}, {"superior", "topten"})


def alike(a, b):
    a, b = key(a), key(b)
    return bool(a and b) and (a.startswith(b[:6]) or b.startswith(a[:6]) or any(a in g and b in g for g in ALIKE))


def pictures():
    """{title key: [(file, publisher or "")]}. Names: Title-Publisher.png, or DiscNNN-Title.png (no publisher known)."""
    out = collections.defaultdict(list)
    for folder, _, names in os.walk(SHOTS):
        for n in sorted(names):
            stem, ext = os.path.splitext(n)
            if ext.lower() not in (".png", ".jpg", ".jpeg", ".bmp", ".gif"):
                continue
            disc = re.match(r"disc[a-z]*\d+[a-z]*-", stem, re.I)
            stem = stem[disc.end():] if disc else stem
            title, _, publisher = stem.partition("-")
            out[key(title)].append((os.path.join(folder, n), "" if disc else publisher.strip("-")))
    return out


def choose(t, have, rivals):
    """(file, why) or None. rivals: how many publishers have a title of this name in the launcher."""
    k, pub = key(t["title"]), t["publisher"]
    hits = have.get(k, [])
    sure = [f for f, p in hits if p and alike(p, pub)]
    if not sure and pub:                            # DiscNNN-ReversiMicroPower
        sure = [f for f, _ in have.get(k + key(pub), [])]
    if sure:
        return sure[0], "publisher"
    others = {key(p) for _, p in hits if p}
    nameless = [f for f, p in hits if not p]
    distinct = len(k) >= 9 and rivals <= 1          # a name two different games hardly share
    if distinct and len(others) <= 1 and hits:
        return (nameless or [hits[0][0]])[0] if not others else next(f for f, p in hits if p), "name"
    if len(k) >= 5 and rivals <= 1 and not others and len({os.path.basename(f).lower().rsplit(".", 1)[0] for f in nameless}) == 1:
        return nameless[0], "only one"
    return None


def titles(lib, *sections):
    return [t for t in lib.titles.values() if t["section"] in sections]


def match(lib):
    have, names = pictures(), collections.defaultdict(set)
    for t in titles(lib, "beeb"):
        names[key(t["title"])].add(key(t["publisher"])[:6])
    out, missed = {}, []
    for t in titles(lib, "beeb", "electron"):
        hit = choose(t, have, len(names[key(t["title"])]))
        if hit:
            out[t["id"]] = hit
        else:
            missed.append(t)
    return out, missed, have


def do_pictures(lib, report):
    from PIL import Image
    found, missed, have = match(lib)
    for s in ("beeb", "electron"):
        print(s, sum(k.startswith(s) for k in found), collections.Counter(w for k, (_, w) in found.items() if k.startswith(s)))
    print("same name but left out:", sum(key(t["title"]) in have for t in missed))
    if report:
        return found, missed, have
    os.makedirs(os.path.join(MEDIA, "pictures"), exist_ok=True)
    index, total = {}, 0
    for tid, (path, _) in found.items():
        with open(path, "rb") as f:
            name = hashlib.sha1(f.read()).hexdigest()[:16] + ".webp"
        out = os.path.join(MEDIA, "pictures", name)
        if not os.path.exists(out):
            im = Image.open(path).convert("RGB")
            im.thumbnail((640, 640))
            im.save(out, quality=82, method=6)
            total += os.path.getsize(out)
        index[tid] = name
    write("pictures.json", index)
    print(len(index), "titles,", len(set(index.values())), "pictures,", total // 1000, "KB new")


def write(name, what):
    path = os.path.join(MEDIA, name)
    os.makedirs(MEDIA, exist_ok=True)
    with open(path + ".new", "w", encoding="utf-8", newline="\n") as f:
        json.dump(what, f, indent=1, ensure_ascii=False)
    os.replace(path + ".new", path)


def wiki(**q):
    q.update(format="json", formatversion="2")
    time.sleep(1.5)
    r = urllib.request.Request("https://en.wikipedia.org/w/api.php?" + urllib.parse.urlencode(q), headers={"User-Agent": "game-title-matcher/1.0"})
    for wait in (10, 30, 60, None):
        try:
            with urllib.request.urlopen(r, timeout=40) as f:
                return json.load(f)
        except urllib.error.HTTPError as e:
            if e.code != 429 or wait is None:
                raise
            after = e.headers.get("Retry-After", "")
            time.sleep(max(wait, int(after)) if after.isdigit() else wait)


def do_wikipedia(lib, report):
    """Only articles in the category of BBC Micro and Electron games, so "Adventure" or "Snooker" can't be something else."""
    pages, more = [], {}
    while True:
        d = wiki(action="query", list="categorymembers", cmtitle="Category:BBC Micro and Acorn Electron games", cmlimit="500", cmnamespace="0", **more)
        pages += [m["title"] for m in d["query"]["categorymembers"]]
        if "continue" not in d:
            break
        more = d["continue"]
    by = collections.defaultdict(list)
    for p in pages:
        by[key(p)].append(p)
    want = {t["id"]: by[key(t["title"])][0] for t in titles(lib, "beeb", "electron", "atom") if len(by.get(key(t["title"]), [])) == 1}
    need, text = sorted(set(want.values())), {}
    for i in range(0, len(need), 20):
        d = wiki(action="query", prop="extracts|info", exintro="1", explaintext="1", exlimit="20", inprop="url", titles="|".join(need[i:i + 20]))
        for p in d["query"]["pages"]:
            if p.get("extract"):
                text[p["title"]] = {"title": p["title"], "text": p["extract"].strip(), "url": p["fullurl"]}
    out, dropped = {}, []
    for tid, page in want.items():
        t, a = lib.titles[tid], text.get(page)
        if not a:
            continue
        pub = key(t["publisher"])
        # another publisher's game of the same name: sure only when the article names ours, or the name is long enough to be the only one
        ok = (len(pub) >= 3 and pub[:6] in key(a["text"])) or (len(key(t["title"])) >= 8 and t["section"] != "atom")
        if ok:
            out[tid] = a
        else:
            dropped.append(f"{t['title']} | {t['publisher']} | {page}")
    print(len(pages), "articles;", {s: sum(k.startswith(s) for k in out) for s in ("beeb", "electron", "atom")}, "; left out as unsure:", len(dropped))
    if report:
        print(*dropped, sep="\n")
        return
    write("wikipedia.json", out)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=("pictures", "wikipedia"))
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--disks", default=os.path.join(ROOT, "downloads", "sdcard", "multi_disk_image.img"))
    args = ap.parse_args()
    {"pictures": do_pictures, "wikipedia": do_wikipedia}[args.what](library.Library(args.disks), args.report)
