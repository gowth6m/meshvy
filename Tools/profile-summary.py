#!/usr/bin/env python3
"""Summarises a Time Profiler export: where the main thread spent its time.

    xcrun xctrace export --input run.trace \
        --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > profile.xml
    python3 Tools/profile-summary.py profile.xml [--top 40] [--ours Packages]

Prints the functions with the most samples on the main thread, by self time
(the frame on top of the stack) and by total time (anywhere in the stack).
xctrace writes each value once with an id and refers back to it with ref=,
so the parser keeps every element it has seen by id.
"""
import os
import re
import sys
import xml.etree.ElementTree as ET
from collections import Counter


def our_types(root):
    """Names of the structs, classes and enums declared under `root`."""
    names = set()
    for folder, _, files in os.walk(root):
        for file in files:
            if file.endswith(".swift"):
                with open(os.path.join(folder, file), encoding="utf-8") as handle:
                    names.update(re.findall(r"\b(?:struct|class|enum)\s+([A-Z]\w+)", handle.read()))
    return names


def main():
    path = sys.argv[1]
    top = int(sys.argv[sys.argv.index("--top") + 1]) if "--top" in sys.argv else 40
    by_id = {}
    ours = our_types(sys.argv[sys.argv.index("--ours") + 1]) if "--ours" in sys.argv else set()
    word = re.compile(r"[A-Za-z_]\w*")

    def is_ours(name):
        return any(token in ours for token in word.findall(name))

    nearest_ours = Counter()
    our_total = Counter()

    def resolve(element):
        ref = element.get("ref")
        return by_id.get(ref, element) if ref else element

    def remember(element):
        for child in element.iter():
            if child.get("id"):
                by_id[child.get("id")] = child

    self_time = Counter()
    total_time = Counter()
    samples = 0
    for _, row in ET.iterparse(path, events=("end",)):
        if row.tag != "row":
            continue
        remember(row)
        thread = row.find("thread")
        thread = resolve(thread) if thread is not None else None
        name = (thread.get("fmt") or "") if thread is not None else ""
        if "Main Thread" not in name:
            continue
        backtrace = row.find("backtrace")
        if backtrace is None:
            backtrace = row.find("tagged-backtrace/backtrace")
        if backtrace is None:
            continue
        backtrace = resolve(backtrace)
        frames = [resolve(frame).get("name") or "?" for frame in backtrace.findall("frame")]
        if not frames:
            continue
        samples += 1
        self_time[frames[0]] += 1
        for frame in set(frames):
            total_time[frame] += 1
        if ours:
            mine = [frame for frame in frames if is_ours(frame)]
            if mine:
                nearest_ours[mine[0]] += 1
            for frame in set(mine):
                our_total[frame] += 1

    if samples == 0:
        print("no main-thread samples found")
        return
    print(f"main-thread samples: {samples}")
    sections = [("SELF", self_time), ("TOTAL", total_time)]
    if ours:
        # Our own code on the stack: the innermost of our frames in each
        # sample says whose layout or body the time is spent under.
        sections += [("OURS, innermost", nearest_ours), ("OURS, total", our_total)]
    for title, counter in sections:
        print(f"\n== {title} ==")
        for name, count in counter.most_common(top):
            print(f"{100 * count / samples:5.1f}%  {count:6d}  {name[:160]}")


if __name__ == "__main__":
    main()
