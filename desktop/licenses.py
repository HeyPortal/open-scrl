#!/usr/bin/env python3
"""Writes the licenses of every Rust package built into the Mac app to a text file.

    python3 licenses.py OUT

package-mac.sh runs this, so the list always matches Cargo.lock. It needs the packages' sources,
which building the app downloads.
"""
import json
import re
import subprocess
import sys
from pathlib import Path

TARGET = "aarch64-apple-darwin"
# Which text to show when a package offers a choice, best first.
CHOICES = ["MIT", "ZLIB", "BSD", "UNLICENSE", "APACHE"]
MIT = """MIT License

Copyright (c) {who}

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
associated documentation files (the "Software"), to deal in the Software without restriction,
including without limitation the rights to use, copy, modify, merge, publish, distribute,
sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or
substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT
OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE."""


def built_in():
    """The packages that end up in the app, not the ones that only build it."""
    data = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--locked", "--format-version", "1", "--filter-platform", TARGET]))
    packages = {p["id"]: p for p in data["packages"]}
    nodes = {n["id"]: n for n in data["resolve"]["nodes"]}
    root = data["resolve"]["root"]
    found, todo = set(), [root]
    while todo:
        at = todo.pop()
        for dep in nodes[at]["deps"]:
            normal = any(k["kind"] is None for k in dep["dep_kinds"])
            macro = any("proc-macro" in t["kind"] for t in packages[dep["pkg"]]["targets"])
            if normal and not macro and dep["pkg"] not in found:
                found.add(dep["pkg"])
                todo.append(dep["pkg"])
    return sorted((packages[i] for i in found - {root}), key=lambda p: (p["name"], p["version"]))


def texts(package):
    """The license files to show for a package, and any notices it has."""
    folder = Path(package["manifest_path"]).parent
    files = [f for f in sorted(folder.iterdir())
             if f.is_file() and re.match(r"(licen[cs]e|copying|unlicense|notice)", f.name, re.I)]
    notices = [f for f in files if f.name.upper().startswith("NOTICE")]
    files = [f for f in files if f not in notices]
    if re.search(r"\bOR\b|/", package["license"] or ""):
        for choice in CHOICES:
            chosen = [f for f in files if choice in f.name.upper()]
            if chosen:
                files = chosen
                break
    return ["\n".join(line.rstrip() for line in f.read_text(errors="replace").strip().splitlines())
            for f in files + notices]


def main():
    packages = built_in()
    shared, missing = {}, []
    for package in packages:
        found = texts(package)
        if not found:
            missing.append(package)
        for text in found:
            shared.setdefault(text, []).append(package)
    # A few packages name a license without including its text.
    for package in missing:
        if not re.search(r"\bMIT\b", package["license"] or ""):
            sys.exit(f"{package['name']} has no license text")
        people = [re.sub(r"\s*<.*>", "", a) for a in package["authors"]]
        who = ", ".join(people) or f"the {package['name']} authors"
        shared.setdefault(MIT.format(who=who), []).append(package)

    rule = "\n" + "=" * 80 + "\n\n"
    out = ["Open-SCRL for Mac uses the open-source packages below. Each license is followed by "
           "the\npackages it covers. Open-SCRL itself is under the MIT License.\n"]
    for text, users in shared.items():
        names = []
        for p in sorted({(p["name"], p["version"]): p for p in users}.values(),
                        key=lambda p: p["name"]):
            where = p["repository"] or f"https://crates.io/crates/{p['name']}"
            names.append(f"{p['name']} {p['version']} ({p['license'] or 'see below'})\n    {where}")
        out.append("\n".join(names) + "\n\n" + text + "\n")
    Path(sys.argv[1]).write_text(rule.join(out))
    print(f"{len(packages)} packages, {len(shared)} license texts, "
          f"{len(missing)} without a text of their own")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main()
