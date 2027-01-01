#!/bin/bash
# Lines covered per module, as Markdown. Run after
# `swift test --enable-code-coverage`. A report, not a gate.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - "$(swift test --enable-code-coverage --show-codecov-path)" <<'PY'
import collections, json, sys

lines = collections.defaultdict(lambda: [0, 0])
for file in json.load(open(sys.argv[1]))["data"][0]["files"]:
    if "/Sources/" in file["filename"] and "/checkouts/" not in file["filename"]:
        module = file["filename"].split("/Sources/")[1].split("/")[0]
        lines[module][0] += file["summary"]["lines"]["covered"]
        lines[module][1] += file["summary"]["lines"]["count"]
print("| Module | Lines covered |\n|---|---|")
for module, (covered, count) in sorted(lines.items()):
    print(f"| {module} | {100 * covered // max(count, 1)}% |")
PY
