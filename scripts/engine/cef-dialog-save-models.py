#!/usr/bin/env python3
"""Validate/apply the inactive, exact-version native save-model overlay.

This deliberately does not edit the active media series, vendor, or CEF pin.
Apply the normal local patches and media series to a matching source checkout
first. A framework must be built and independently verified before activation.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MANIFEST = ROOT / "engine-patches/cef/dialog-save-models/series.pending.json"


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def safe_relative(value: str) -> Path:
    path = PurePosixPath(value)
    if path.is_absolute() or not path.parts or any(x in (".", "..") for x in path.parts):
        raise ValueError(f"Unsafe overlay path: {value}")
    return Path(*path.parts)


def load_manifest(path: Path) -> dict:
    manifest = json.loads(path.read_text())
    if manifest.get("schema") != 1 or manifest.get("status") != "inactive-unbuilt":
        raise ValueError("Expected the inactive, unbuilt dialog overlay schema")
    patch = path.parent / safe_relative(manifest["patch"])
    if digest(patch.read_bytes()) != manifest["patch_sha256"]:
        raise ValueError("Dialog patch digest mismatch")
    paths = [item["path"] for item in manifest["files"]]
    if len(paths) != len(set(paths)):
        raise ValueError("Duplicate overlay path")
    for name in paths:
        safe_relative(name)
    return manifest


def assert_commits(tree: Path, manifest: dict) -> None:
    for directory, key in ((tree, "chromium_commit"), (tree / "cef", "cef_commit")):
        commit = subprocess.check_output(
            ["git", "-C", str(directory), "rev-parse", "HEAD"], text=True
        ).strip()
        if commit != manifest[key]:
            raise ValueError(f"Wrong {key}: expected {manifest[key]}, got {commit}")


def assert_active_series(manifest: dict) -> None:
    key = subprocess.check_output(
        ["python3", str(ROOT / "scripts/engine/cef-engine.py"), "key"], text=True
    ).strip()
    if key != manifest["requires_active_patch_key"]:
        raise ValueError("Active base series changed; rebase the pending dialog overlay first")


def read_input(tree: Path, manifest: dict) -> tuple[str, dict[str, bytes | None]]:
    """Reject modified/mixed input before writing any source file."""
    tree = tree.resolve()
    originals = {}
    states = set()
    for item in manifest["files"]:
        relative = safe_relative(item["path"])
        path = tree / relative
        # An overlay must never follow a source symlink out of its checkout.
        if path.is_symlink() or tree not in path.resolve().parents:
            raise ValueError(f"Unsafe source path: {relative}")
        data = path.read_bytes() if path.exists() else None
        originals[str(relative)] = data
        actual = digest(data) if data is not None else None
        if actual == item["base_sha256"]:
            states.add("base")
        elif actual == item["final_sha256"]:
            states.add("final")
        else:
            raise ValueError(f"Source digest mismatch: {relative}")
    if len(states) != 1:
        raise ValueError("Partially applied dialog overlay; restore exact input first")
    return states.pop(), originals


def stage_overlay(tree: Path, manifest_path: Path, manifest: dict) -> tuple[str, dict[str, bytes | None], dict[str, bytes]]:
    state, originals = read_input(tree, manifest)
    if state == "final":
        return state, originals, {}
    with tempfile.TemporaryDirectory(prefix="crack-dialog-overlay-") as temp:
        staged = Path(temp)
        for name, data in originals.items():
            if data is None:
                continue
            target = staged / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        patch = manifest_path.parent / manifest["patch"]
        result = subprocess.run(
            ["patch", "--batch", "--fuzz=0", "-p1", "-i", str(patch.resolve())],
            cwd=staged, text=True, capture_output=True,
        )
        if result.returncode:
            raise ValueError(f"Exact patch application failed:\n{result.stdout}{result.stderr}")
        output = {}
        for item in manifest["files"]:
            name = item["path"]
            data = (staged / name).read_bytes()
            if digest(data) != item["final_sha256"]:
                raise ValueError(f"Unexpected staged output digest: {name}")
            output[name] = data
        unexpected = {str(p.relative_to(staged)) for p in staged.rglob("*") if p.is_file()} - set(output)
        if unexpected:
            raise ValueError(f"Patch created unexpected files: {sorted(unexpected)}")
        return state, originals, output


def write_atomic(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = path.stat().st_mode & 0o777 if path.exists() else 0o644
    fd, name = tempfile.mkstemp(prefix=".crack-dialog-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
        os.chmod(name, mode)
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def apply_output(tree: Path, manifest: dict, originals: dict[str, bytes | None], output: dict[str, bytes]) -> None:
    # Revalidate after staging so another source edit cannot be overwritten.
    _, current = read_input(tree, manifest)
    if current != originals:
        raise ValueError("Source changed while staging")
    changed = []
    try:
        for name, data in output.items():
            write_atomic(tree / name, data)
            changed.append(name)
    except BaseException:
        for name in reversed(changed):
            original = originals[name]
            if original is None:
                (tree / name).unlink(missing_ok=True)
            else:
                write_atomic(tree / name, original)
        raise


def assert_predecessor(tree: Path, manifest: dict, predecessor_path: Path) -> None:
    raw = predecessor_path.read_bytes()
    if digest(raw) != manifest["requires_predecessor_manifest_sha256"]:
        raise ValueError("Primary dialog manifest changed; rebase the save-model overlay")
    predecessor = json.loads(raw)
    patch = predecessor_path.parent / safe_relative(predecessor["patch"])
    if digest(patch.read_bytes()) != manifest["requires_predecessor_patch_sha256"]:
        raise ValueError("Primary dialog patch changed; rebase the save-model overlay")
    own = {x["path"]: x for x in manifest["files"]}
    for item in predecessor["files"]:
        name = item["path"]
        if name in own:
            if own[name]["base_sha256"] != item["final_sha256"]:
                raise ValueError(f"Wrong predecessor output for overlapping file: {name}")
            continue
        path = tree / safe_relative(name)
        if path.is_symlink() or tree not in path.resolve().parents:
            raise ValueError(f"Unsafe predecessor source path: {name}")
        if not path.is_file() or digest(path.read_bytes()) != item["final_sha256"]:
            raise ValueError(f"Apply the complete primary dialog overlay first: {name}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "apply", "verify"))
    parser.add_argument("--chromium-src", required=True, type=Path)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--predecessor-manifest", type=Path, default=ROOT / "engine-patches/cef/dialogs/series.pending.json")
    args = parser.parse_args()
    tree = args.chromium_src.resolve()
    manifest_path = args.manifest.resolve()
    manifest = load_manifest(manifest_path)
    assert_active_series(manifest)
    assert_commits(tree, manifest)
    assert_predecessor(tree, manifest, args.predecessor_manifest.resolve())
    state, originals, output = stage_overlay(tree, manifest_path, manifest)
    if args.action == "verify" and state != "final":
        raise ValueError("Dialog overlay is not applied")
    if args.action == "apply" and state == "base":
        apply_output(tree, manifest, originals, output)
        state, _ = read_input(tree, manifest)
    result = {
        "status": "inactive-unbuilt", "action": args.action,
        "source_state": state, "files": len(manifest["files"]),
        "patch_sha256": manifest["patch_sha256"],
        "framework_built": False, "vendor_or_pin_modified": False,
        "predecessor_manifest_sha256": manifest["requires_predecessor_manifest_sha256"],
    }
    wire = json.dumps(result, indent=2) + "\n"
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(wire)
    print(wire, end="")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error))
