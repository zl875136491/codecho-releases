#!/usr/bin/env python3
"""Generate and validate Codecho release manifests (latest-<target>.json) and checksums.txt."""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import pathlib
import re
import sys
from typing import Any

VALID_TARGETS = ("pocket", "desktop", "worker")
VALID_CHANNELS = ("stable", "prerelease")
VALID_OS = ("ios", "darwin", "linux")
VALID_ARCH = ("arm64", "amd64", "universal")
VALID_KINDS = ("ipa", "app.zip", "tar.gz", "binary")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


def compute_sha256_and_size(path: pathlib.Path) -> tuple[str, int]:
    """Return (lowercase sha256 hex, size in bytes) for a file."""
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
            size += len(chunk)
    return digest.hexdigest(), size


def parse_notes_lines(changelog: str) -> list[str]:
    """Normalize changelog markdown/text into a clean list of bullet/line items."""
    items: list[str] = []
    for raw_line in changelog.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if line.startswith(("- ", "* ", "• ")):
            line = line[2:].strip()
        if line:
            items.append(line)
    return items


def parse_asset_spec(spec: str) -> tuple[pathlib.Path, str, str, str, str]:
    """Parse '<file_path>|<platform>|<os>|<arch>|<kind>'."""
    parts = spec.split("|")
    if len(parts) != 5:
        raise ValueError(
            f"invalid --asset spec {spec!r}; expected 'path|platform|os|arch|kind'"
        )
    file_path = pathlib.Path(parts[0])
    platform, os_name, arch, kind = (p.strip() for p in parts[1:])
    if not platform:
        raise ValueError(f"empty platform in --asset spec {spec!r}")
    if os_name not in VALID_OS:
        raise ValueError(f"invalid os {os_name!r}; expected one of {VALID_OS}")
    if arch not in VALID_ARCH:
        raise ValueError(f"invalid arch {arch!r}; expected one of {VALID_ARCH}")
    if kind not in VALID_KINDS:
        raise ValueError(f"invalid kind {kind!r}; expected one of {VALID_KINDS}")
    return file_path, platform, os_name, arch, kind


def validate_manifest(data: dict[str, Any]) -> None:
    """Validate manifest dict against the latest.schema.json contract."""
    required = {
        "schema_version",
        "target",
        "channel",
        "version",
        "tag",
        "published_at",
        "release_url",
        "changelog",
        "notes",
        "checksums_url",
        "assets",
    }
    missing = sorted(required - set(data.keys()))
    if missing:
        raise ValueError(f"manifest missing required keys: {', '.join(missing)}")

    allowed = required | {"build", "source_commit"}
    extra = sorted(set(data.keys()) - allowed)
    if extra:
        raise ValueError(f"manifest contains unexpected keys: {', '.join(extra)}")

    if data["schema_version"] != 1:
        raise ValueError(f"unsupported schema_version: {data['schema_version']!r}")
    if data["target"] not in VALID_TARGETS:
        raise ValueError(f"invalid target: {data['target']!r}")
    if data["channel"] not in VALID_CHANNELS:
        raise ValueError(f"invalid channel: {data['channel']!r}")
    if not isinstance(data["version"], str) or not data["version"].strip():
        raise ValueError("version must be a non-empty string")
    expected_prefix = f"{data['target']}-v"
    if not isinstance(data["tag"], str) or not data["tag"].startswith(expected_prefix):
        raise ValueError(f"tag {data['tag']!r} must start with {expected_prefix!r}")
    if not isinstance(data["notes"], list) or not all(isinstance(x, str) for x in data["notes"]):
        raise ValueError("notes must be a list of strings")

    assets = data["assets"]
    if not isinstance(assets, list) or not assets:
        raise ValueError("assets must be a non-empty list")

    seen_names: set[str] = set()
    for asset in assets:
        if not isinstance(asset, dict):
            raise ValueError("each asset must be an object")
        asset_req = {"name", "platform", "os", "arch", "kind", "size", "sha256", "url"}
        asset_missing = sorted(asset_req - set(asset.keys()))
        if asset_missing:
            raise ValueError(f"asset missing keys: {', '.join(asset_missing)}")
        if asset["name"] in seen_names:
            raise ValueError(f"duplicate asset name: {asset['name']!r}")
        seen_names.add(asset["name"])
        if asset["os"] not in VALID_OS:
            raise ValueError(f"invalid asset os: {asset['os']!r}")
        if asset["arch"] not in VALID_ARCH:
            raise ValueError(f"invalid asset arch: {asset['arch']!r}")
        if asset["kind"] not in VALID_KINDS:
            raise ValueError(f"invalid asset kind: {asset['kind']!r}")
        if not isinstance(asset["size"], int) or asset["size"] <= 0:
            raise ValueError(f"asset {asset['name']} size must be positive int")
        if not isinstance(asset["sha256"], str) or not SHA256_RE.match(asset["sha256"]):
            raise ValueError(f"asset {asset['name']} sha256 invalid")
        if not isinstance(asset["url"], str) or not asset["url"].startswith("https://"):
            raise ValueError(f"asset {asset['name']} url must start with https://")


def build_manifest(args: argparse.Namespace) -> tuple[dict[str, Any], list[tuple[str, str]]]:
    """Construct manifest dict and checksum lines from CLI args."""
    if not args.assets:
        raise ValueError("at least one --asset is required")

    changelog = ""
    if args.notes_file:
        changelog = pathlib.Path(args.notes_file).read_text(encoding="utf-8").strip()
    elif args.notes:
        changelog = args.notes.strip()
    if not changelog:
        changelog = f"Release {args.target} v{args.version}"

    published_at = args.published_at
    if not published_at:
        published_at = datetime.datetime.now().astimezone().replace(microsecond=0).isoformat()

    base_download_url = f"https://github.com/{args.repo}/releases/download/{args.tag}"
    release_url = f"https://github.com/{args.repo}/releases/tag/{args.tag}"

    assets_out: list[dict[str, Any]] = []
    checksum_entries: list[tuple[str, str]] = []

    for spec in args.assets:
        file_path, platform, os_name, arch, kind = parse_asset_spec(spec)
        if not file_path.is_file():
            raise FileNotFoundError(f"asset file not found: {file_path}")
        sha256, size = compute_sha256_and_size(file_path)
        if size <= 0:
            raise ValueError(f"asset file is empty: {file_path}")
        name = file_path.name
        checksum_entries.append((sha256, name))
        assets_out.append(
            {
                "name": name,
                "platform": platform,
                "os": os_name,
                "arch": arch,
                "kind": kind,
                "size": size,
                "sha256": sha256,
                "url": f"{base_download_url}/{name}",
            }
        )

    manifest: dict[str, Any] = {
        "schema_version": 1,
        "target": args.target,
        "channel": args.channel,
        "version": args.version,
        "tag": args.tag,
        "published_at": published_at,
        "release_url": release_url,
        "changelog": changelog,
        "notes": parse_notes_lines(changelog),
        "checksums_url": f"{base_download_url}/checksums.txt",
        "assets": assets_out,
    }
    if args.build:
        manifest["build"] = args.build
    if args.source_commit:
        manifest["source_commit"] = args.source_commit

    validate_manifest(manifest)
    return manifest, checksum_entries


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate and validate Codecho release manifests.")
    parser.add_argument("--validate", help="Validate an existing latest-*.json file and exit.")
    parser.add_argument("--target", choices=VALID_TARGETS, help="Release target.")
    parser.add_argument("--repo", default="zl875136491/codecho-releases", help="GitHub owner/repo.")
    parser.add_argument("--channel", choices=VALID_CHANNELS, default="stable", help="Release channel.")
    parser.add_argument("--version", help="Release version string (without leading v).")
    parser.add_argument("--build", default="", help="Optional build number (iOS/macOS CFBundleVersion).")
    parser.add_argument("--tag", help="GitHub Release tag (e.g. pocket-v0.1.0).")
    parser.add_argument("--source-commit", default="", help="Short or full commit SHA of source repo.")
    parser.add_argument("--notes", default="", help="Changelog text.")
    parser.add_argument("--notes-file", default="", help="Path to changelog file.")
    parser.add_argument("--published-at", default="", help="ISO-8601 timestamp override.")
    parser.add_argument(
        "--asset",
        dest="assets",
        action="append",
        default=[],
        help="Asset spec: path|platform|os|arch|kind (repeatable).",
    )
    parser.add_argument("--output", help="Output path for generated JSON manifest.")
    parser.add_argument("--checksums-out", help="Optional output path for checksums.txt.")

    args = parser.parse_args()

    if args.validate:
        path = pathlib.Path(args.validate)
        data = json.loads(path.read_text(encoding="utf-8"))
        validate_manifest(data)
        print(f"OK: {path} is valid ({data['target']} {data['tag']})")
        return 0

    for req in ("target", "version", "tag", "output"):
        if not getattr(args, req):
            parser.error(f"--{req} is required when generating a manifest")

    manifest, checksum_entries = build_manifest(args)

    out_path = pathlib.Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    if args.checksums_out:
        checksum_path = pathlib.Path(args.checksums_out)
        checksum_path.parent.mkdir(parents=True, exist_ok=True)
        lines = [f"{sha}  {name}" for sha, name in checksum_entries]
        checksum_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # noqa: BLE001
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
