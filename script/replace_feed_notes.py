#!/usr/bin/env python3
"""Replace the notes of one published version in a Sparkle feed.

Only the text between the notes markers changes. Everything else stays byte for
byte as published, so the download address, length, build and signature cannot
change by accident.
"""

from __future__ import annotations

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

USAGE = "usage: replace_feed_notes.py FEED_PATH VERSION NOTES_PATH OUTPUT_PATH"

VERSION = re.compile(r"\d+\.\d+\.\d+")
ITEM = re.compile(r"<item>.*?</item>", re.DOTALL)
NOTES = re.compile(
    r'<description sparkle:format="markdown"><!\[CDATA\[(.*?)\]\]></description>',
    re.DOTALL,
)
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def take_notes(feed: str, version: str) -> tuple[str, str]:
    """Return the notes of a version and the rest of the feed without them."""
    root = ET.fromstring(feed)
    items = [
        item
        for item in root.iter("item")
        if item.findtext(f"{SPARKLE}shortVersionString") == version
    ]
    if len(items) != 1:
        raise ValueError(
            f"the feed must serve {version} exactly once, found {len(items)}"
        )
    descriptions = items[0].findall("description")
    if len(descriptions) != 1:
        raise ValueError(f"{version} must have exactly one description")
    notes = descriptions[0].text or ""
    descriptions[0].text = ""
    return notes, ET.tostring(root, encoding="unicode")


def replace_notes(feed: str, version: str, notes: str) -> str:
    if not VERSION.fullmatch(version):
        raise ValueError(f"not a stable version: {version}")
    notes = notes.strip()
    if not notes:
        raise ValueError("the new notes are empty")
    if "]]>" in notes:
        raise ValueError("the new notes contain ]]>, which ends them early")

    _, rest = take_notes(feed, version)
    label = f"<sparkle:shortVersionString>{version}</sparkle:shortVersionString>"
    blocks = [
        (item.start() + block.start(1), item.start() + block.end(1))
        for item in ITEM.finditer(feed)
        if label in item.group()
        for block in NOTES.finditer(item.group())
    ]
    if len(blocks) != 1:
        raise ValueError(
            f"{version} must have exactly one Markdown notes block, "
            f"found {len(blocks)}"
        )
    start, end = blocks[0]
    result = f"{feed[:start]}{notes}\n{feed[end:]}"

    # Read the result the way Sparkle does and compare everything else.
    if take_notes(result, version) != (f"{notes}\n", rest):
        raise ValueError("more than the notes would change")
    return result


def main(arguments: list[str]) -> int:
    if len(arguments) != 4:
        print(USAGE, file=sys.stderr)
        return 2

    feed_path, version, notes_path, output_path = arguments
    try:
        # Bytes keep the line endings of the feed.
        feed = Path(feed_path).read_bytes().decode("utf-8")
        notes = Path(notes_path).read_text(encoding="utf-8")
        result = replace_notes(feed, version, notes)
    except (ET.ParseError, ValueError) as error:
        print(f"feed notes: {error}", file=sys.stderr)
        return 1

    Path(output_path).write_bytes(result.encode("utf-8"))
    print(f"feed notes: replaced the notes of {version}, nothing else changed")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
