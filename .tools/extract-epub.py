#!/usr/bin/env python3
"""Extract the EPUB in $1 (default: ~/Documents/Godot Game Engine Projects Build.epub)
into ./.book/ as one plain-text file per book section, plus index.json.

Usage:  python3 .tools/extract-epub.py [path-to.epub]
"""
import html
import json
import os
import re
import sys
import zipfile
from xml.etree import ElementTree as ET

BOOK = os.path.expanduser(
    sys.argv[1] if len(sys.argv) > 1
    else "~/Documents/Godot Game Engine Projects Build.epub"
)
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".book")
OUT = os.path.normpath(OUT)
NS = {"n": "http://www.daisy.org/z3986/2005/ncx/"}


def to_text(raw: str) -> str:
    raw = re.sub(r"<(h[1-6])[^>]*>", r"\n\n## ", raw)
    raw = re.sub(r"</h[1-6]>", "\n", raw)
    raw = re.sub(r"<p[^>]*>", "\n", raw)
    raw = re.sub(r"</p>", "\n", raw)
    raw = re.sub(r"<li[^>]*>", "\n- ", raw)
    raw = re.sub(r"<br\s*/?>", "\n", raw)
    raw = re.sub(r'<img[^>]*alt="([^"]*)"[^>]*>', r"[IMAGE: \1]", raw)
    raw = re.sub(r"<[^>]+>", "", raw)
    txt = html.unescape(raw)
    txt = re.sub(r"\n{3,}", "\n\n", txt)
    txt = re.sub(r"[ \t]+", " ", txt)
    return txt.strip()


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    with zipfile.ZipFile(BOOK) as zf:
        zf.extractall(OUT)

    ncx = open(os.path.join(OUT, "toc.ncx"), encoding="utf-8").read()
    root = ET.fromstring(ncx)
    order = []

    def walk(node):
        for point in node.findall("n:navPoint", NS):
            label = point.find("n:navLabel/n:text", NS)
            content = point.find("n:content", NS)
            if label is not None and content is not None:
                order.append((label.text.strip(), content.get("src")))
            walk(point)

    walk(root.find("n:navMap", NS))

    index = []
    for i, (title, src) in enumerate(order):
        path = os.path.join(OUT, src)
        if not src or not os.path.exists(path):
            continue
        body = to_text(open(path, encoding="utf-8").read())
        slug = re.sub(r"[^A-Za-z0-9]+", "-", title)[:60].strip("-").lower()
        name = f"{i:03d}-{slug}.txt"
        with open(os.path.join(OUT, name), "w", encoding="utf-8") as fh:
            fh.write(f"# {title}\n\n{body}\n")
        index.append({"i": i, "title": title, "src": src, "file": name, "chars": len(body)})

    with open(os.path.join(OUT, "index.json"), "w", encoding="utf-8") as fh:
        json.dump(index, fh, indent=1)

    for entry in index:
        if entry["chars"] > 400:
            print(f"{entry['i']:3} {entry['chars']:7} {entry['title'][:70]}")


if __name__ == "__main__":
    main()
