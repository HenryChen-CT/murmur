"""Generate update-manifest.json for Murmur.app.

Records version, bundle_id, runtime_version, and SHA-256 hashes of all files
under Contents/Resources/pipeline/ (excluding __pycache__ and .DS_Store).
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

IGNORED_DIRS = {"__pycache__"}
IGNORED_FILES = {".DS_Store"}


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def collect_pipeline_hashes(pipeline_dir: Path) -> dict[str, str]:
    hashes: dict[str, str] = {}
    if not pipeline_dir.is_dir():
        return hashes
    for path in sorted(pipeline_dir.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(pipeline_dir)
        if any(part in IGNORED_DIRS for part in rel.parts):
            continue
        if path.name in IGNORED_FILES:
            continue
        hashes[rel.as_posix()] = file_sha256(path)
    return hashes


def build_manifest(version: str, bundle_id: str, runtime_version: int, pipeline_dir: Path) -> dict:
    return {
        "version": version.strip().lstrip("v"),
        "bundle_id": bundle_id.strip(),
        "runtime_version": int(runtime_version),
        "pipeline": collect_pipeline_hashes(pipeline_dir),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate Murmur update-manifest.json")
    parser.add_argument("--version", required=True)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--runtime-version", type=int, required=True)
    parser.add_argument("--pipeline-dir", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    manifest = build_manifest(args.version, args.bundle_id, args.runtime_version, args.pipeline_dir)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
