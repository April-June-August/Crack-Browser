#!/usr/bin/env python3
"""Apply the inactive read-only auth metadata overlay after both dialog overlays.

Exact hashes and predecessor outputs are checked before staging with zero fuzz.
This never modifies the active engine series, vendor, pin, or installed data.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MANIFEST = ROOT / "engine-patches/cef/auth-metadata/series.pending.json"
spec = importlib.util.spec_from_file_location("cef_auth_overlay_core", ROOT / "scripts/engine/cef-dialogs.py")
core = importlib.util.module_from_spec(spec)
spec.loader.exec_module(core)
# Reuse the audited atomic/rollback and exact staging implementation. Build
# snapshots retain this helper and cef-dialogs.py together, under the same ROOT.
digest = core.digest
safe_relative = core.safe_relative
load_manifest = core.load_manifest
stage_overlay = core.stage_overlay
apply_output = core.apply_output
read_input = core.read_input
write_atomic = core.write_atomic


def assert_predecessors(tree: Path, manifest: dict, primary_path: Path,
                        predecessor_path: Path) -> None:
    tree = tree.resolve()
    primary_path, predecessor_path = primary_path.resolve(), predecessor_path.resolve()
    expected = ((primary_path, "requires_primary_manifest_sha256", "requires_primary_patch_sha256"),
                (predecessor_path, "requires_predecessor_manifest_sha256", "requires_predecessor_patch_sha256"))
    loaded = []
    for path, manifest_key, patch_key in expected:
        if digest(path.read_bytes()) != manifest[manifest_key]:
            raise ValueError("Predecessor manifest digest mismatch: " + path.name)
        predecessor = load_manifest(path)
        patch = path.parent / safe_relative(predecessor["patch"])
        if digest(patch.read_bytes()) != manifest[patch_key]:
            raise ValueError("Predecessor patch digest mismatch: " + patch.name)
        for key in ("cef_commit", "chromium_commit", "requires_active_patch_key"):
            if predecessor[key] != manifest[key]:
                raise ValueError("Predecessor source/base identity mismatch: " + key)
        loaded.append(predecessor)
    primary, secondary = loaded
    if secondary["requires_predecessor_manifest_sha256"] != manifest["requires_primary_manifest_sha256"] or secondary["requires_predecessor_patch_sha256"] != manifest["requires_primary_patch_sha256"]:
        raise ValueError("Secondary overlay does not follow the frozen primary")
    outputs = {item["path"]: item["final_sha256"] for item in primary["files"]}
    for item in secondary["files"]:
        if item["path"] in outputs and item["base_sha256"] != outputs[item["path"]]:
            raise ValueError("Secondary overlap does not consume primary output: " + item["path"])
        outputs[item["path"]] = item["final_sha256"]
    own = {item["path"]: item for item in manifest["files"]}
    for name, expected_hash in outputs.items():
        if name in own:
            if own[name]["base_sha256"] != expected_hash:
                raise ValueError("Auth overlay does not consume predecessor output: " + name)
            continue
        path = tree / safe_relative(name)
        if path.is_symlink() or tree not in path.resolve().parents:
            raise ValueError("Unsafe predecessor source path: " + name)
        if not path.is_file() or digest(path.read_bytes()) != expected_hash:
            raise ValueError("Apply both complete dialog overlays first: " + name)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "apply", "verify"))
    parser.add_argument("--chromium-src", required=True, type=Path)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--primary-manifest", type=Path, default=ROOT / "engine-patches/cef/dialogs/series.pending.json")
    parser.add_argument("--predecessor-manifest", type=Path, default=ROOT / "engine-patches/cef/dialog-save-models/series.pending.json")
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    tree, path = args.chromium_src.resolve(), args.manifest.resolve()
    manifest = load_manifest(path)
    core.assert_active_series(manifest)
    core.assert_commits(tree, manifest)
    assert_predecessors(tree, manifest, args.primary_manifest, args.predecessor_manifest)
    state, originals, output = stage_overlay(tree, path, manifest)
    if args.action == "verify" and state != "final":
        raise ValueError("Auth metadata overlay is not applied")
    if args.action == "apply" and state == "base":
        apply_output(tree, manifest, originals, output)
        state, _ = read_input(tree, manifest)
    result = dict(status="inactive-unbuilt", action=args.action, source_state=state,
                  files=len(manifest["files"]), patch_sha256=manifest["patch_sha256"],
                  primary_manifest_sha256=manifest["requires_primary_manifest_sha256"],
                  predecessor_manifest_sha256=manifest["requires_predecessor_manifest_sha256"],
                  framework_built=False, vendor_or_pin_modified=False)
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
