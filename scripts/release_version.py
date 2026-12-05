#!/usr/bin/env python3
"""Release version computation and validation for Asky.

Replaces the version-numbering prose rule previously in .agent-guides/release.md:
by default, increment only the integer patch segment (x.x.x -> x.x.(patch+1))
without carrying into minor/major (e.g. 0.0.9 -> 0.0.10 -> 0.0.11).
"""
from __future__ import annotations

import re
import subprocess
from pathlib import Path

SEMVER_RE = re.compile(r'^(\d+)\.(\d+)\.(\d+)$')


def parse_version(version: str) -> tuple[int, int, int]:
    match = SEMVER_RE.match(version.strip())
    if not match:
        raise ValueError(f'Invalid version {version!r}: expected x.x.x integers')
    return int(match.group(1)), int(match.group(2)), int(match.group(3))


def next_patch_version(latest: str) -> str:
    major, minor, patch = parse_version(latest)
    return f'{major}.{minor}.{patch + 1}'


def latest_release_version(repo: Path) -> str | None:
    out = subprocess.check_output(
        ['git', '-C', str(repo), 'tag', '--list', 'v*.*.*', '--sort=-v:refname'],
        text=True,
    )
    for line in out.splitlines():
        candidate = line.strip().lstrip('v')
        if SEMVER_RE.match(candidate):
            return candidate
    return None


def validate_release_version(version: str, latest: str | None, allow_version_jump: bool = False) -> None:
    parse_version(version)
    if latest is None or allow_version_jump:
        return
    expected = next_patch_version(latest)
    if version != expected:
        raise ValueError(
            f'Release version {version!r} does not match expected next patch {expected!r} '
            f'(from latest {latest!r}). Pass --allow-version-jump to intentionally change major/minor.'
        )
