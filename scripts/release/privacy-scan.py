#!/usr/bin/env python3
"""Check that a built Crack.app, or a zip of it, names nothing about its builder.

  scripts/release/privacy-scan.py build/Crack.app
  scripts/release/privacy-scan.py Crack-<version>-macos-<cpu>.zip

Every file is read as raw bytes, so strings, symbol tables and resources are
all covered. Reported, as a category and a count per file and never as a value:

  identifier      the user name, full name, computer, local host and host name
                  of the build machine, its home directory and its git
                  identity (read now, never stored)
  home path       /Users/<name>, other than /Users/Shared
  volume path     /Volumes/<name>, other than macOS's own /System/Volumes
  temporary path  a per-user /var/folders directory
  finder data     .DS_Store files
  resource fork   AppleDouble ._ entries or a __MACOSX folder
  time zone       zip entries stored in local time instead of UTC

Exit status is 1 when anything is found.
"""
import os
import re
import subprocess
import sys
import tempfile
import zipfile
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

PATTERNS = [
    (re.compile(rb"/Users/(?!Shared\b)[A-Za-z0-9._-]+"), "home path"),
    (re.compile(rb"(?<!/System)/Volumes/[A-Za-z0-9._ -]+"), "volume path"),
    (re.compile(rb"(?:/private)?/var/folders/[A-Za-z0-9_+-]+/"), "temporary path"),
]


def output(*cmd):
    r = subprocess.run(cmd, capture_output=True, text=True, cwd=ROOT)
    return r.stdout.strip() if r.returncode == 0 else ""


def identifiers():
    terms = {output(*cmd) for cmd in (
        ["whoami"], ["id", "-F"], ["hostname"], ["hostname", "-s"],
        ["scutil", "--get", "ComputerName"], ["scutil", "--get", "LocalHostName"],
        ["scutil", "--get", "HostName"])}
    for key in ("user.email", "user.name"):
        value = output("git", "config", "--get", key)
        if not value.endswith("@users.noreply.github.com"):
            terms.add(value)
    terms.add(str(Path.home()))
    # Copyright holders named in LICENSE are public by design.
    license_file = ROOT / "LICENSE"
    if license_file.is_file():
        terms -= set(re.findall(r"(?m)^Copyright \(c\) \d{4}(?:-\d{4})? (.+?)\s*$", license_file.read_text()))
    terms = sorted((t for t in terms if len(t) >= 3), key=len, reverse=True)
    if not terms:
        return None
    return re.compile(b"|".join(re.escape(t.encode()) for t in terms), re.I)


def scan_tree(root, findings):
    terms = identifiers()
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root).as_posix()
        if path.name == ".DS_Store":
            findings[(rel, "finder data")] += 1
        if path.name.startswith("._") or "__MACOSX" in path.parts:
            findings[(rel, "resource fork")] += 1
        if path.is_symlink() or not path.is_file():
            continue
        data = path.read_bytes()
        if terms is not None:
            n = sum(1 for _ in terms.finditer(data))
            if n:
                findings[(rel, "identifier")] += n
        for rx, why in PATTERNS:
            n = sum(1 for _ in rx.finditer(data))
            if n:
                findings[(rel, why)] += n


def ut_mtime(extra):
    """Modification time (UTC) from a zip entry's Unix time field, if any."""
    i = 0
    while i + 4 <= len(extra):
        tag = int.from_bytes(extra[i:i + 2], "little")
        size = int.from_bytes(extra[i + 2:i + 4], "little")
        body = extra[i + 4:i + 4 + size]
        if tag == 0x5455 and size >= 5 and body[0] & 1:  # extended timestamp
            return int.from_bytes(body[1:5], "little")
        if tag == 0x5855 and size >= 8:  # Info-ZIP Unix: access, then modification
            return int.from_bytes(body[4:8], "little")
        i += 4 + size
    return None


def scan_zip(archive, findings):
    with zipfile.ZipFile(archive) as z:
        for info in z.infolist():
            mtime = ut_mtime(info.extra)
            if mtime is None:
                continue
            stored = datetime(*info.date_time, tzinfo=timezone.utc).timestamp()
            if abs(stored - mtime) > 2:
                findings[(info.filename, "time zone")] += 1
        with tempfile.TemporaryDirectory(prefix="crack-privacy-scan-") as td:
            # ditto restores the archive as macOS would, keeping any ._ entries
            # visible as files rather than merging them back into attributes.
            subprocess.run(["/usr/bin/ditto", "-x", "-k", "--norsrc", "--noextattr", str(archive), td], check=True)
            scan_tree(Path(td), findings)


def main(argv):
    if len(argv) != 1:
        raise SystemExit(__doc__)
    target = Path(argv[0])
    findings = Counter()
    if target.is_dir():
        scan_tree(target, findings)
    elif zipfile.is_zipfile(target):
        scan_zip(target, findings)
    else:
        raise SystemExit(f"Not an app bundle or zip: {target}")
    if not findings:
        print(f"privacy scan: nothing found in {target.name}")
        return 0
    by_kind = Counter()
    for (path, why), n in sorted(findings.items()):
        print(f"  {why}: {n} in {path}")
        by_kind[why] += n
    print(f"privacy scan failed for {target.name}: " + ", ".join(f"{why} {n}" for why, n in sorted(by_kind.items())), file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
