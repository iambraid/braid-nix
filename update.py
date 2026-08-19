#!/usr/bin/env python3
"""Update script for the braid package.

Downloads the two published braid CLI binaries (x86_64-linux, aarch64-darwin)
for a given version from github.com/iambraid/braid-releases, computes their
Nix SRI hashes, writes versions/<version>.json, and (unless the new version
is older than what's already tracked) advances the `current` pointer that
flake.nix uses for `packages.braid` / `packages.default`.

Usage:
    ./update.py                 # auto-detect the latest braid-releases tag
    ./update.py 0.2.3           # fetch a specific version
    ./update.py 0.2.3 --force   # re-fetch/overwrite even if already tracked

Only stdlib is used on purpose, so this runs with a bare `python3` - no nix,
no venv, no third-party packages - matching how nix-claude-code's update.nu
is invoked via `nix shell ... -c nu`, just without the Nix dependency.

Prints the resulting version as the last line of stdout, for CI to capture
(e.g. `VERSION=$(./update.py | tail -1)`), mirroring update.nu's convention.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
VERSIONS_DIR = SCRIPT_DIR / "versions"
CURRENT_MARKER = SCRIPT_DIR / "current"

RELEASES_REPO = "iambraid/braid-releases"
RELEASES_API_LATEST = f"https://api.github.com/repos/{RELEASES_REPO}/releases/latest"
DOWNLOAD_BASE = f"https://github.com/{RELEASES_REPO}/releases/download"

# Nix system -> braid-releases asset suffix. braid only ships binaries for
# these two platforms (see systems.nix); there is no linux-arm64 or
# darwin-x64 asset to track.
PLATFORM_ASSET_SUFFIX = {
    "x86_64-linux": "linux-x64",
    "aarch64-darwin": "darwin-arm64",
}

VERSION_RE = re.compile(r"^\d+\.\d+\.\d+$")


def semver_key(version: str) -> tuple[int, int, int]:
    """Sort key for plain MAJOR.MINOR.PATCH version strings."""
    parts = version.split(".")
    if len(parts) != 3 or not all(p.isdigit() for p in parts):
        raise ValueError(f"Not a plain MAJOR.MINOR.PATCH version: {version!r}")
    return tuple(int(p) for p in parts)  # type: ignore[return-value]


def http_get(url: str, *, headers: dict[str, str] | None = None) -> bytes:
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return resp.read()


def github_headers() -> dict[str, str]:
    headers = {
        "User-Agent": "braid-nix-update-script",
        "Accept": "application/vnd.github+json",
    }
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def fetch_latest_version() -> str:
    """Ask the GitHub Releases API for the newest braid-releases tag."""
    data = json.loads(http_get(RELEASES_API_LATEST, headers=github_headers()))
    tag = data["tag_name"]
    version = tag[1:] if tag.startswith("v") else tag
    if not VERSION_RE.match(version):
        raise SystemExit(f"Unexpected tag_name from braid-releases: {tag!r}")
    return version


def get_existing_versions() -> list[str]:
    names = [p.stem for p in VERSIONS_DIR.glob("*.json")]
    return sorted(names, key=semver_key)


def download_asset(url: str) -> tuple[bytes, str, int]:
    """Download an asset, returning (bytes, sri-sha256, size)."""
    print(f"  downloading {url}", file=sys.stderr)
    req = urllib.request.Request(url, headers={"User-Agent": "braid-nix-update-script"})
    with urllib.request.urlopen(req, timeout=300) as resp:
        data = resp.read()

    digest = hashlib.sha256(data).digest()
    sri = "sha256-" + base64.b64encode(digest).decode("ascii")
    return data, sri, len(data)


def fetch_version_sources(version: str) -> dict:
    """Download both platform assets for `version` and build the sources dict."""
    platforms = {}
    for nix_system, suffix in PLATFORM_ASSET_SUFFIX.items():
        asset = f"braid-{version}-{suffix}"
        url = f"{DOWNLOAD_BASE}/v{version}/{asset}"
        try:
            data, sri, size = download_asset(url)
        except urllib.error.HTTPError as err:
            raise SystemExit(f"Failed to download {url}: {err}") from err
        del data  # only needed transiently to hash; don't hold every asset in memory longer than necessary
        platforms[nix_system] = {
            "asset": asset,
            "url": url,
            "hash": sri,
            "size": size,
        }
    return {"version": version, "platforms": platforms}


def write_version_sources(version: str, sources: dict) -> Path:
    VERSIONS_DIR.mkdir(parents=True, exist_ok=True)
    path = VERSIONS_DIR / f"{version}.json"
    path.write_text(json.dumps(sources, indent=2) + "\n")
    return path


def read_current() -> str | None:
    if not CURRENT_MARKER.exists():
        return None
    value = CURRENT_MARKER.read_text().strip()
    return value or None


def write_current(version: str) -> None:
    CURRENT_MARKER.write_text(version + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "version",
        nargs="?",
        default=None,
        help="Version to fetch (e.g. 0.2.3). Defaults to the latest braid-releases tag.",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Re-download and overwrite even if versions/<version>.json already exists.",
    )
    args = parser.parse_args()

    version = args.version or fetch_latest_version()
    if not VERSION_RE.match(version):
        raise SystemExit(f"Version must look like MAJOR.MINOR.PATCH, got: {version!r}")

    existing_versions = get_existing_versions()
    current = read_current()
    print(f"Requested version: {version}", file=sys.stderr)
    print(f"Existing versions: {', '.join(existing_versions) or '(none)'}", file=sys.stderr)
    print(f"Current pointer:   {current or '(none)'}", file=sys.stderr)

    version_path = VERSIONS_DIR / f"{version}.json"
    if version_path.exists() and not args.force:
        print(f"versions/{version}.json already exists, skipping download (use --force to refetch).", file=sys.stderr)
    else:
        print(f"Fetching braid {version}...", file=sys.stderr)
        sources = fetch_version_sources(version)
        path = write_version_sources(version, sources)
        print(f"Wrote {path.relative_to(SCRIPT_DIR)}", file=sys.stderr)

    # Advance `current` only if this version is not older than what's already
    # tracked, so a stray/manual run for an old version can't regress the
    # flake's default package.
    if current is None or semver_key(version) >= semver_key(current):
        if current != version:
            write_current(version)
            print(f"Marked current -> {version}", file=sys.stderr)
    else:
        print(f"{version} is older than current ({current}); leaving `current` untouched.", file=sys.stderr)

    # Final line: the version, for CI to capture (`./update.py | tail -1`).
    print(version)


if __name__ == "__main__":
    main()
