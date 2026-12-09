#!/usr/bin/env python3
"""Stage the inactive final dialog gaps after all three frozen dialog overlays.

Exact source hashes, the complete ordered predecessor chain, and zero patch
fuzz are required. This does not activate an engine or change vendor/pin/data.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MANIFEST = ROOT / "engine-patches/cef/dialog-final-gaps/series.pending.json"
spec = importlib.util.spec_from_file_location("cef_final_gaps_core", ROOT / "scripts/engine/cef-dialogs.py")
core = importlib.util.module_from_spec(spec)
spec.loader.exec_module(core)
digest = core.digest


def successor_rows(paths: list[Path]) -> dict:
    """Files a later combined-engine layer rewrites, keyed by source path.

    A later layer's output is accepted for a dialog file only when that layer's
    recorded input is exactly the dialog chain's final state (as
    cef-download-lifecycle.py's stacked_final does), so the dialog content is
    still verified through the successor's own before/after hashes.
    """
    rows = {}
    for path in paths:
        successor = json.loads(path.read_text())
        if successor.get("schema") != 1:
            raise ValueError("Unsupported successor manifest: " + str(path))
        for row in successor["files"]:
            if row["path"] in rows:
                raise ValueError("Successor manifests overlap: " + row["path"])
            rows[row["path"]] = row
    return rows


def assert_predecessors(tree: Path, manifest: dict, primary_path: Path,
                        save_path: Path, auth_path: Path, successors: dict | None = None) -> None:
    tree = tree.resolve()
    successors = successors or {}
    expected = (
        (primary_path, "requires_primary_manifest_sha256", "requires_primary_patch_sha256"),
        (save_path, "requires_save_model_manifest_sha256", "requires_save_model_patch_sha256"),
        (auth_path, "requires_predecessor_manifest_sha256", "requires_predecessor_patch_sha256"),
    )
    loaded = []
    for path, manifest_key, patch_key in expected:
        path = path.resolve()
        if digest(path.read_bytes()) != manifest[manifest_key]:
            raise ValueError("Predecessor manifest digest mismatch: " + path.name)
        predecessor = core.load_manifest(path)
        patch = path.parent / core.safe_relative(predecessor["patch"])
        if digest(patch.read_bytes()) != manifest[patch_key]:
            raise ValueError("Predecessor patch digest mismatch: " + patch.name)
        for key in ("cef_commit", "chromium_commit", "requires_active_patch_key"):
            if predecessor[key] != manifest[key]:
                raise ValueError("Predecessor source/base identity mismatch: " + key)
        loaded.append(predecessor)
    primary, save, auth = loaded
    if (save["requires_predecessor_manifest_sha256"] != manifest["requires_primary_manifest_sha256"] or
            save["requires_predecessor_patch_sha256"] != manifest["requires_primary_patch_sha256"]):
        raise ValueError("Save overlay does not follow the frozen primary")
    if (auth["requires_primary_manifest_sha256"] != manifest["requires_primary_manifest_sha256"] or
            auth["requires_primary_patch_sha256"] != manifest["requires_primary_patch_sha256"] or
            auth["requires_predecessor_manifest_sha256"] != manifest["requires_save_model_manifest_sha256"] or
            auth["requires_predecessor_patch_sha256"] != manifest["requires_save_model_patch_sha256"]):
        raise ValueError("Auth overlay does not follow the frozen primary/save overlays")

    outputs = {}
    for predecessor in loaded:
        for item in predecessor["files"]:
            name = item["path"]
            if name in outputs and item["base_sha256"] != outputs[name]:
                raise ValueError("Predecessor overlap does not consume prior output: " + name)
            outputs[name] = item["final_sha256"]
    own = {item["path"]: item for item in manifest["files"]}
    for name, expected_hash in outputs.items():
        if name in own:
            if own[name]["base_sha256"] != expected_hash:
                raise ValueError("Final gaps overlay does not consume predecessor output: " + name)
            continue
        path = tree / core.safe_relative(name)
        if path.is_symlink() or tree not in path.resolve().parents:
            raise ValueError("Unsafe predecessor source path: " + name)
        actual = digest(path.read_bytes()) if path.is_file() else None
        later = successors.get(name)
        if actual == expected_hash:
            continue
        if later and later["before"] == expected_hash and actual == later["after"]:
            continue
        raise ValueError("Apply all three complete dialog overlays first: " + name)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "apply", "verify"))
    parser.add_argument("--chromium-src", required=True, type=Path)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--primary-manifest", type=Path, default=ROOT / "engine-patches/cef/dialogs/series.pending.json")
    parser.add_argument("--save-model-manifest", type=Path, default=ROOT / "engine-patches/cef/dialog-save-models/series.pending.json")
    parser.add_argument("--predecessor-manifest", type=Path, default=ROOT / "engine-patches/cef/auth-metadata/series.pending.json")
    parser.add_argument("--report", type=Path)
    parser.add_argument("--successor-manifest", type=Path, action="append", default=[],
                        help="verify only: a later combined-engine layer that rewrites a dialog file")
    args = parser.parse_args()
    tree, path = args.chromium_src.resolve(), args.manifest.resolve()
    manifest = core.load_manifest(path)
    core.assert_active_series(manifest)
    core.assert_commits(tree, manifest)
    if args.successor_manifest and args.action != "verify":
        raise ValueError("--successor-manifest is only valid with verify")
    own_paths = {item["path"] for item in manifest["files"]}
    successors = successor_rows([p.resolve() for p in args.successor_manifest])
    if own_paths & successors.keys():
        raise ValueError("A successor layer rewrites a final-gaps file; verify it explicitly")
    assert_predecessors(tree, manifest, args.primary_manifest,
                        args.save_model_manifest, args.predecessor_manifest, successors)
    state, originals, output = core.stage_overlay(tree, path, manifest)
    if args.action == "verify" and state != "final":
        raise ValueError("Final dialog gaps overlay is not applied")
    if args.action == "apply" and state == "base":
        core.apply_output(tree, manifest, originals, output)
        state, _ = core.read_input(tree, manifest)
    result = dict(status="inactive-unbuilt", action=args.action, source_state=state,
                  files=len(manifest["files"]), patch_sha256=manifest["patch_sha256"],
                  primary_manifest_sha256=manifest["requires_primary_manifest_sha256"],
                  save_model_manifest_sha256=manifest["requires_save_model_manifest_sha256"],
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
