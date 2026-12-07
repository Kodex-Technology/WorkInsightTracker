#!/usr/bin/env python3
"""Read and update the Flutter app version in pubspec.yaml."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import NamedTuple

ROOT = Path(__file__).resolve().parents[1]
PUBSPEC_PATH = ROOT / "pubspec.yaml"
DIST_DIR = ROOT / "dist"
VERSION_LINE = re.compile(r"(?m)^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$")
SET_VERSION = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")


class Version(NamedTuple):
    major: int
    minor: int
    patch: int
    build: int

    @property
    def app_version(self) -> str:
        return f"{self.major}.{self.minor}.{self.patch}"

    def __str__(self) -> str:
        return f"{self.app_version}+{self.build}"


def read_version(path: Path = PUBSPEC_PATH) -> Version:
    content = path.read_text(encoding="utf-8")
    match = VERSION_LINE.search(content)
    if match is None:
        raise ValueError(f"{path.name} must contain version: X.Y.Z+N.")
    return Version(*(int(part) for part in match.groups()))


def write_version(version: Version, path: Path = PUBSPEC_PATH) -> None:
    content = path.read_text(encoding="utf-8")
    updated, count = VERSION_LINE.subn(f"version: {version}", content, count=1)
    if count != 1:
        raise ValueError(f"{path.name} must contain version: X.Y.Z+N.")
    path.write_text(updated, encoding="utf-8")


def set_version(value: str, path: Path = PUBSPEC_PATH) -> Version:
    match = SET_VERSION.fullmatch(value)
    if match is None:
        raise ValueError("Version must be X.Y.Z (without a build number).")
    current = read_version(path)
    version = Version(*(int(part) for part in match.groups()), current.build)
    write_version(version, path)
    return version


def bump_version(part: str, path: Path = PUBSPEC_PATH) -> Version:
    if part not in {"patch", "minor", "major"}:
        raise ValueError("Bump must be patch, minor, or major.")
    current = read_version(path)
    major, minor, patch = current[:3]
    if part == "major":
        major, minor, patch = major + 1, 0, 0
    elif part == "minor":
        minor, patch = minor + 1, 0
    else:
        patch += 1
    version = Version(major, minor, patch, current.build + 1)
    write_version(version, path)
    return version


def release_banner(platform: str, version: Version) -> str:
    if platform not in {"mac", "window"}:
        raise ValueError("Platform must be mac or window.")
    return (
        f'==== RELEASE BUILT: {platform}  version {version.app_version} '
        f'(build {version.build}) -> set app_version "{version.app_version}" '
        f'for platform "mac" AND "window" in the backend ====\n'
        "Commit and push pubspec.yaml so the Windows build uses the same version."
    )


def _verify_macos_app(app_path: Path, version: Version) -> None:
    import plistlib

    info_path = app_path / "Contents" / "Info.plist"
    with info_path.open("rb") as source:
        info = plistlib.load(source)
    actual_version = info.get("CFBundleShortVersionString")
    actual_build = str(info.get("CFBundleVersion"))
    if actual_version != version.app_version or actual_build != str(version.build):
        raise ValueError(
            "Built macOS app version mismatch: "
            f"expected {version.app_version} ({version.build}), "
            f"found {actual_version} ({actual_build})."
        )

def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def record_release(
    platform: str,
    artifact: Path,
    *,
    app_path: Path | None = None,
    dist_dir: Path = DIST_DIR,
    pubspec_path: Path = PUBSPEC_PATH,
) -> str:
    version = read_version(pubspec_path)
    if platform == "mac":
        if app_path is None:
            raise ValueError("The built macOS .app path is required.")
        _verify_macos_app(app_path, version)
    elif platform != "window":
        raise ValueError("Platform must be mac or window.")
    if not artifact.is_file():
        raise ValueError(f"Release artifact does not exist: {artifact}")
    dist_dir.mkdir(parents=True, exist_ok=True)
    info = {
        "platform": platform,
        "version": version.app_version,
        "build": version.build,
        "file_name": artifact.name,
        "sha256": _sha256(artifact),
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }
    (dist_dir / "release-info.json").write_text(
        json.dumps(info, indent=2) + "\n", encoding="utf-8"
    )
    return release_banner(platform, version)


def check_windows_version(
    *,
    pubspec_path: Path = PUBSPEC_PATH,
    release_info_path: Path = DIST_DIR / "release-info.json",
) -> None:
    if not release_info_path.is_file():
        return
    try:
        info = json.loads(release_info_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError(f"Cannot read {release_info_path}: {error}") from error
    current = read_version(pubspec_path)
    if (
        info.get("platform") == "window"
        and info.get("version") == current.app_version
        and int(info.get("build", -1)) == current.build
    ):
        raise ValueError(
            f"pubspec.yaml is still at the previous Windows release "
            f"{current.app_version} (build {current.build}). Pull the latest "
            "release version before creating another Windows installer."
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("show")
    bump = commands.add_parser("bump")
    bump.add_argument("part", choices=("patch", "minor", "major"))
    set_command = commands.add_parser("set")
    set_command.add_argument("version")
    commands.add_parser("check-windows")
    release = commands.add_parser("release")
    release.add_argument("platform", choices=("mac", "window"))
    release.add_argument("--file", required=True, type=Path)
    release.add_argument("--app", type=Path)
    args = parser.parse_args(argv)
    try:
        if args.command == "show":
            print(read_version())
        elif args.command == "bump":
            print(bump_version(args.part))
        elif args.command == "set":
            print(set_version(args.version))
        elif args.command == "check-windows":
            check_windows_version()
            print("Windows version check passed.")
        else:
            print(
                record_release(
                    args.platform,
                    args.file,
                    app_path=args.app,
                )
            )
    except (OSError, ValueError) as error:
        sys.exit(f"Version error: {error}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
