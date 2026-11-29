#!/usr/bin/env python3
"""Fail if any repository text file contains an emoji. Emojis are not allowed in this repository."""
import re
import subprocess
import sys

# Code-point ranges, written as numbers so this file contains no emoji itself.
RANGES = [
    (0x1F000, 0x1FAFF),  # emoticons, pictographs, transport, symbols
    (0x2600, 0x27BF),    # misc symbols, dingbats
    (0x2B00, 0x2BFF),    # arrows and stars used as emoji
    (0x231A, 0x231B),    # watch, hourglass
    (0x2328, 0x2328),    # keyboard
    (0x23CF, 0x23CF),    # eject
    (0x23E9, 0x23F3),    # media controls, alarm clock, stopwatch, timer
    (0x23F8, 0x23FA),    # pause, stop, record
    (0xFE0F, 0xFE0F),    # emoji presentation selector
    (0x200D, 0x200D),    # zero-width joiner
    (0x20E3, 0x20E3),    # combining keycap
]
EMOJI = re.compile("[" + "".join(f"{chr(a)}-{chr(b)}" for a, b in RANGES) + "]")

files = subprocess.run(
    ["git", "ls-files", "--cached", "--others", "--exclude-standard"],
    capture_output=True, text=True, check=True,
).stdout.split("\n")

hits = 0
for path in filter(None, files):
    try:
        with open(path, encoding="utf-8") as f:
            for n, line in enumerate(f, 1):
                if EMOJI.search(line):
                    print(f"{path}:{n}: {line.strip()[:100]}")
                    hits += 1
    except (UnicodeDecodeError, IsADirectoryError, FileNotFoundError):
        continue

if hits:
    print(f"\n{hits} line(s) contain emojis. Remove them.")
    sys.exit(1)
print("No emojis found.")
