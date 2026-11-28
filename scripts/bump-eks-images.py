#!/usr/bin/env python3
"""Rewrite ONLY the backend/frontend image repository and tag lines in
helm/chat-app/values-eks.yaml.

Usage: bump-eks-images.py <values-file> <ecr-registry> <short-sha>

The script walks the YAML lines and replaces, inside the top-level
`frontend:` and `backend:` blocks only:
    repository: -> <registry>/chatapp-frontend|backend
    tag:        -> <short-sha>
Any other section (e.g. mongodb, which inherits mongo:7.0 from values.yaml)
is left untouched, so the mongodb image tag can never be clobbered again
(the old sed range /^backend:/,$ rewrote it - see git history).
"""

import sys

path, registry, sha = sys.argv[1], sys.argv[2], sys.argv[3]

with open(path, encoding="utf-8") as f:
    lines = f.read().splitlines(keepends=True)

out = []
section = None
changed = {"repository": 0, "tag": 0}

for line in lines:
    stripped = line.rstrip("\n")

    # Track the current top-level key (lines starting at column 0 ending in ':').
    if stripped and not stripped.startswith((" ", "#")) and stripped.endswith(":"):
        section = stripped[:-1]

    if section == "frontend" and stripped.startswith("    repository:"):
        line = f"    repository: {registry}/chatapp-frontend\n"
        changed["repository"] += 1
    elif section == "frontend" and stripped.startswith("    tag:"):
        line = f"    tag: {sha}\n"
        changed["tag"] += 1
    elif section == "backend" and stripped.startswith("    repository:"):
        line = f"    repository: {registry}/chatapp-backend\n"
        changed["repository"] += 1
    elif section == "backend" and stripped.startswith("    tag:"):
        line = f"    tag: {sha}\n"
        changed["tag"] += 1

    out.append(line)

assert changed["repository"] == 2, f"expected to rewrite 2 repository lines, got {changed}"
assert changed["tag"] == 2, f"expected to rewrite 2 tag lines, got {changed}"

with open(path, "w", encoding="utf-8") as f:
    f.write("".join(out))

print(f"updated {path}: {changed['repository']} repository lines, {changed['tag']} tag lines")
