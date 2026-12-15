#!/usr/bin/env python3
"""Read-only, bounded source context. Run from repository root."""
import argparse
import pathlib
import re
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("query", help="literal symbol/text; use --regex for regex")
    parser.add_argument("--regex", action="store_true")
    parser.add_argument("--path", default="", help="restrict to path substring")
    parser.add_argument("--radius", type=int, default=8)
    parser.add_argument("--matches", type=int, default=12)
    parser.add_argument("--chars", type=int, default=10000)
    args = parser.parse_args()
    if not args.query or not 0 <= args.radius <= 100 or not 1 <= args.matches <= 100 or not 500 <= args.chars <= 100000:
        parser.error("query required; radius 0–100; matches 1–100; chars 500–100000")
    try:
        pattern = re.compile(args.query if args.regex else re.escape(args.query), re.IGNORECASE)
    except re.error as exc:
        parser.error(str(exc))
    root = pathlib.Path(subprocess.check_output(
        ["git", "rev-parse", "--show-toplevel"], text=True).strip())
    paths = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).decode("utf-8").split("\0")
    count = used = 0
    for name in paths:
        path = pathlib.Path(name)
        if not name.startswith(("Sources/", "Checks/", "Tests/", "scripts/")):
            continue
        if "/vendor/" in name or args.path not in name:
            continue
        if path.suffix not in {".swift", ".py", ".c", ".h", ".sh"}:
            continue
        source = root / path
        if source.is_symlink() or not source.is_file():
            continue
        try:
            lines = source.read_text(encoding="utf-8").splitlines()
        except (OSError, UnicodeError):
            continue
        emitted_until = 0
        for index, line in enumerate(lines):
            if not pattern.search(line) or index < emitted_until:
                continue
            start = max(emitted_until, index - args.radius)
            end = min(len(lines), index + args.radius + 1)
            block = f"\n--- {name}:{start + 1}-{end} (match {index + 1}) ---\n"
            block += "\n".join(f"{i + 1}: {lines[i]}" for i in range(start, end)) + "\n"
            if count >= args.matches or used + len(block) > args.chars:
                print("[context limit reached; narrow --path/query or adjust budget]", file=sys.stderr)
                return
            print(block, end="")
            count += 1
            used += len(block)
            emitted_until = end
    if not count:
        print("No matching tracked source lines.", file=sys.stderr)


if __name__ == "__main__":
    main()
