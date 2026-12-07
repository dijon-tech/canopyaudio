#!/usr/bin/env python3
"""Pull the files embedded in install-canopy.sh (quoted heredocs) out into a folder.

Used by the tests and CI so the Python and templates inside the single-file installer can be
imported and checked without installing anything. Not shipped to boxes.

    python tools/extract.py install-canopy.sh OUTDIR
"""
import re
import sys
from pathlib import Path

START = re.compile(r"^cat > (\S+) <<'([A-Z0-9_]+)'$")


def extract(installer: Path, outdir: Path) -> dict:
    lines = Path(installer).read_text().split("\n")
    files, i = {}, 0
    while i < len(lines):
        m = START.match(lines[i])
        if not m:
            i += 1
            continue
        target, tag = m.group(1), m.group(2)
        body, i = [], i + 1
        while i < len(lines) and lines[i] != tag:
            body.append(lines[i])
            i += 1
        if i >= len(lines):
            raise ValueError(f"heredoc for {target} never ends (missing {tag})")
        dest = Path(outdir) / target.lstrip("/")
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text("\n".join(body) + "\n")
        files[target] = dest
        i += 1
    return files


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: extract.py install-canopy.sh OUTDIR")
    for t, p in extract(Path(sys.argv[1]), Path(sys.argv[2])).items():
        print(f"{t} -> {p}")
