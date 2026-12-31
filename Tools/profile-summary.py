#!/usr/bin/env python3
"""Summarises a Time Profiler export: where the main thread spent its time.

    xcrun xctrace export --input run.trace \
        --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > profile.xml
    python3 Tools/profile-summary.py profile.xml [--top 40]

Prints the functions with the most samples on the main thread, by self time
(the frame on top of the stack) and by total time (anywhere in the stack).
xctrace writes each value once with an id and refers back to it with ref=,
so the parser keeps every element it has seen by id.
"""
import sys
import xml.etree.ElementTree as ET
from collections import Counter


def main():
    path = sys.argv[1]
    top = int(sys.argv[sys.argv.index("--top") + 1]) if "--top" in sys.argv else 40
    by_id = {}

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

    if samples == 0:
        print("no main-thread samples found")
        return
    print(f"main-thread samples: {samples}")
    for title, counter in (("SELF", self_time), ("TOTAL", total_time)):
        print(f"\n== {title} ==")
        for name, count in counter.most_common(top):
            print(f"{100 * count / samples:5.1f}%  {count:6d}  {name[:160]}")


if __name__ == "__main__":
    main()
