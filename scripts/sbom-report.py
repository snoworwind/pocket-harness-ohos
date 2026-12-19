"""Summarize Grype matches without copying untrusted package text into CI markup."""
import collections
import json
import re
import sys
from pathlib import Path


def safe(text):
    return re.sub(r"[^a-zA-Z0-9._+@:/,-]", "?", text)[:150]


def report(path):
    scan = json.loads(path.read_text(encoding="utf-8"))
    rows = set()
    for match in scan["matches"]:
        pkg, vuln = match["artifact"], match["vulnerability"]
        rows.add((vuln["severity"], pkg["name"], pkg["version"], vuln["id"],
                  tuple(vuln.get("fix", {}).get("versions") or [])))
    levels = ["Critical", "High", "Medium", "Low", "Negligible", "Unknown"]
    counts = collections.Counter(row[0] for row in rows)
    print("## Grype dependency scan\n")
    print(" · ".join(f"{level} {counts[level]}" for level in levels))
    print("\nVersion matches require review. See grype.json for evidence and advisory links.\n")
    if rows:
        print("| Severity | Component | Version | Advisory | Fix versions |")
        print("|---|---|---|---|---|")
        for level, name, version, advisory, fixes in sorted(
                rows, key=lambda row: (levels.index(row[0]), row[1:]))[:50]:
            print("| " + " | ".join(map(safe, (level, name, version, advisory,
                                               ",".join(fixes) or "-"))) + " |")
    if counts["High"] or counts["Critical"]:
        print("\n**Review high and critical matches before distribution.**")


if __name__ == "__main__":
    report(Path(sys.argv[1]))
