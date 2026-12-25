#!/usr/bin/env python3
"""Independent post-release verifier for Asky's GitHub Release DMG and Homebrew Cask.

Prevents "feed/Cask updated before release artifact is live" (PM-291 class 404s),
truncated uploads, and SHA-256 drift between `Casks/asky.rb` and the remote DMG.

Pure Python 3 standard library; zero third-party dependencies.

Usage:
  python3 scripts/verify-release.py --cask Casks/asky.rb
  python3 scripts/verify-release.py --tag v0.4.6 --cask Casks/asky.rb
  python3 scripts/verify-release.py --dry-run
"""
from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import sys
import tempfile
import threading
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CASK = ROOT / "Casks/asky.rb"
DEFAULT_MIN_BYTES = 5 * 1024 * 1024      # 5 MiB minimum sanity threshold for macOS DMG
DEFAULT_MAX_BYTES = 500 * 1024 * 1024    # 500 MiB upper sanity bound
CHUNK_BYTES = 256 * 1024
SHA256_HEX_RE = re.compile(r"^[0-9a-fA-F]{64}$")
USER_AGENT = "AskyReleaseVerifier/1.0"


@dataclass(frozen=True)
class CaskSpec:
    path: str
    version: str
    sha256: str
    raw_url: str
    resolved_url: str
    auto_updates: bool


@dataclass(frozen=True)
class VerificationResult:
    ok: bool
    tag: str
    version: str
    url: str
    http_status: int | None
    content_length: int | None
    streamed_bytes: int | None
    expected_sha256: str
    actual_sha256: str | None
    sidecar_sha256: str | None
    errors: list[str]


def parse_cask(cask_path: Path) -> CaskSpec:
    if not cask_path.is_file():
        raise ValueError(f"Cask file does not exist: {cask_path}")
    text = cask_path.read_text(encoding="utf-8")

    if ":no_check" in text:
        raise ValueError(f"{cask_path}: sha256 :no_check is forbidden; pin an explicit 64-hex SHA-256")
    if "/releases/latest/" in text:
        raise ValueError(f"{cask_path}: mutable /releases/latest/ URL is forbidden; pin a versioned tag URL")

    ver_m = re.search(r'^\s*version\s+"([^"]+)"', text, re.M)
    sha_m = re.search(r'^\s*sha256\s+"([^"]+)"', text, re.M)
    url_m = re.search(r'^\s*url\s+"([^"]+)"', text, re.M)
    if not ver_m:
        raise ValueError(f"{cask_path}: missing `version \"...\"` entry")
    if not sha_m:
        raise ValueError(f"{cask_path}: missing `sha256 \"...\"` entry")
    if not url_m:
        raise ValueError(f"{cask_path}: missing `url \"...\"` entry")

    version = ver_m.group(1).strip()
    sha256 = sha_m.group(1).strip().lower()
    raw_url = url_m.group(1).strip()
    if not SHA256_HEX_RE.match(sha256):
        raise ValueError(f"{cask_path}: invalid SHA-256 digest {sha256!r} (expected 64 hex chars)")

    resolved_url = raw_url.replace("#{version}", version)
    if "#{" in resolved_url:
        raise ValueError(f"{cask_path}: unresolved Ruby interpolation in URL {resolved_url!r}")

    auto_updates = re.search(r"^\s*auto_updates\s+true\b", text, re.M) is not None
    return CaskSpec(
        path=str(cask_path),
        version=version,
        sha256=sha256,
        raw_url=raw_url,
        resolved_url=resolved_url,
        auto_updates=auto_updates,
    )


def normalize_tag(tag: str) -> tuple[str, str]:
    cleaned = tag.strip()
    if not cleaned:
        raise ValueError("Empty --tag argument")
    version = cleaned[1:] if cleaned.startswith("v") else cleaned
    return f"v{version}", version


def _fetch_sidecar_sha256(sidecar_url: str, timeout: float) -> str:
    req = urllib.request.Request(sidecar_url, headers={"User-Agent": USER_AGENT}, method="GET")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        body = resp.read(4096).decode("utf-8", errors="replace").strip()
    token = body.split()[0] if body else ""
    if not SHA256_HEX_RE.match(token):
        raise ValueError(f"Invalid SHA-256 sidecar payload at {sidecar_url}: {body!r}")
    return token.lower()


def verify_release(
    spec: CaskSpec,
    *,
    tag: str | None = None,
    override_url: str | None = None,
    min_bytes: int = DEFAULT_MIN_BYTES,
    max_bytes: int = DEFAULT_MAX_BYTES,
    timeout: float = 30.0,
    check_sidecar: bool = False,
) -> VerificationResult:
    errors: list[str] = []
    if tag is not None:
        canonical_tag, tag_version = normalize_tag(tag)
        if tag_version != spec.version:
            errors.append(
                f"Tag/Cask version mismatch: --tag {canonical_tag} ({tag_version}) != {spec.path} version {spec.version!r}"
            )
    else:
        canonical_tag = f"v{spec.version}"

    if not spec.auto_updates:
        errors.append(f"{spec.path}: missing `auto_updates true` declaration")

    target_url = override_url or spec.resolved_url
    http_status: int | None = None
    content_length: int | None = None
    streamed_bytes: int | None = None
    actual_sha256: str | None = None
    sidecar_sha256: str | None = None

    if errors:
        return VerificationResult(
            ok=False,
            tag=canonical_tag,
            version=spec.version,
            url=target_url,
            http_status=None,
            content_length=None,
            streamed_bytes=None,
            expected_sha256=spec.sha256,
            actual_sha256=None,
            sidecar_sha256=None,
            errors=errors,
        )

    # Step 1: HEAD preflight when supported, falling back cleanly if CDN rejects HEAD.
    head_req = urllib.request.Request(target_url, headers={"User-Agent": USER_AGENT}, method="HEAD")
    try:
        with urllib.request.urlopen(head_req, timeout=timeout) as head_resp:
            http_status = getattr(head_resp, "status", head_resp.getcode())
            raw_len = head_resp.headers.get("Content-Length")
            if raw_len is not None and raw_len.isdigit():
                content_length = int(raw_len)
    except urllib.error.HTTPError as exc:
        if exc.code not in (405, 501):
            http_status = exc.code
            errors.append(
                f"Remote DMG unreachable (HTTP {exc.code}) at {target_url} — release asset may still be uploading or unpublished (PM-291 guard)"
            )
            return VerificationResult(
                ok=False,
                tag=canonical_tag,
                version=spec.version,
                url=target_url,
                http_status=http_status,
                content_length=content_length,
                streamed_bytes=None,
                expected_sha256=spec.sha256,
                actual_sha256=None,
                sidecar_sha256=None,
                errors=errors,
            )
    except urllib.error.URLError as exc:
        errors.append(f"Network error contacting {target_url}: {exc.reason}")
        return VerificationResult(
            ok=False,
            tag=canonical_tag,
            version=spec.version,
            url=target_url,
            http_status=None,
            content_length=None,
            streamed_bytes=None,
            expected_sha256=spec.sha256,
            actual_sha256=None,
            sidecar_sha256=None,
            errors=errors,
        )

    # Step 2: Stream full GET payload to verify HTTP 200, exact Content-Length, and SHA-256 parity.
    get_req = urllib.request.Request(target_url, headers={"User-Agent": USER_AGENT}, method="GET")
    try:
        with urllib.request.urlopen(get_req, timeout=timeout) as resp:
            http_status = getattr(resp, "status", resp.getcode())
            if http_status != 200:
                errors.append(f"Expected HTTP 200 for DMG download, got HTTP {http_status}")
            raw_len = resp.headers.get("Content-Length")
            if raw_len is not None:
                if not raw_len.isdigit():
                    errors.append(f"Malformed Content-Length header: {raw_len!r}")
                else:
                    content_length = int(raw_len)
            if content_length is None:
                errors.append("Missing Content-Length header on release DMG response")
            elif content_length < min_bytes:
                errors.append(
                    f"Content-Length {content_length} bytes is below minimum DMG threshold ({min_bytes} bytes)"
                )
            elif content_length > max_bytes:
                errors.append(
                    f"Content-Length {content_length} bytes exceeds maximum DMG threshold ({max_bytes} bytes)"
                )

            digest = hashlib.sha256()
            total = 0
            while True:
                chunk = resp.read(CHUNK_BYTES)
                if not chunk:
                    break
                digest.update(chunk)
                total += len(chunk)
            streamed_bytes = total
            actual_sha256 = digest.hexdigest().lower()

            if content_length is not None and streamed_bytes != content_length:
                errors.append(
                    f"Truncated transfer: streamed {streamed_bytes} bytes != Content-Length {content_length} bytes"
                )
            if streamed_bytes < min_bytes:
                errors.append(
                    f"Downloaded artifact size {streamed_bytes} bytes is below minimum threshold ({min_bytes} bytes)"
                )
            if actual_sha256 != spec.sha256:
                errors.append(
                    f"SHA-256 mismatch: remote DMG {actual_sha256} != {spec.path} {spec.sha256}"
                )
    except urllib.error.HTTPError as exc:
        http_status = exc.code
        errors.append(f"GET failed with HTTP {exc.code} at {target_url}")
    except urllib.error.URLError as exc:
        errors.append(f"GET network failure at {target_url}: {exc.reason}")

    if check_sidecar and not errors:
        sidecar_url = target_url + ".sha256"
        try:
            sidecar_sha256 = _fetch_sidecar_sha256(sidecar_url, timeout=timeout)
            if sidecar_sha256 != spec.sha256:
                errors.append(
                    f"Sidecar .sha256 mismatch: {sidecar_sha256} != {spec.path} {spec.sha256}"
                )
        except Exception as exc:  # noqa: BLE001
            errors.append(f"Failed verifying sidecar {sidecar_url}: {exc}")

    return VerificationResult(
        ok=len(errors) == 0,
        tag=canonical_tag,
        version=spec.version,
        url=target_url,
        http_status=http_status,
        content_length=content_length,
        streamed_bytes=streamed_bytes,
        expected_sha256=spec.sha256,
        actual_sha256=actual_sha256,
        sidecar_sha256=sidecar_sha256,
        errors=errors,
    )


def run_dry_run_self_test(cask_path: Path) -> dict:
    """Validate repo Cask syntax and exercise 200/404/size/hash/tag checks against a local server."""
    repo_spec = parse_cask(cask_path)
    if not repo_spec.auto_updates:
        raise RuntimeError(f"{cask_path}: expected `auto_updates true`")

    synthetic_dmg = b"ASKY-SYNTHETIC-DMG-HEADER\n" + (b"\x5a\xa5\x00\xff" * 16384)  # ~65.5 KiB
    good_sha = hashlib.sha256(synthetic_dmg).hexdigest()
    tiny_dmg = b"too-small"

    class _FixtureHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: object) -> None:
            return

        def _serve(self, head_only: bool) -> None:
            if self.path == "/releases/download/v9.9.9/Asky-9.9.9-macos-arm64.dmg":
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(len(synthetic_dmg)))
                self.end_headers()
                if not head_only:
                    self.wfile.write(synthetic_dmg)
            elif self.path == "/releases/download/v9.9.9/Asky-9.9.9-macos-arm64.dmg.sha256":
                payload = f"{good_sha}  Asky-9.9.9-macos-arm64.dmg\n".encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                if not head_only:
                    self.wfile.write(payload)
            elif self.path == "/releases/download/v9.9.9/tiny.dmg":
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(len(tiny_dmg)))
                self.end_headers()
                if not head_only:
                    self.wfile.write(tiny_dmg)
            else:
                self.send_response(404)
                self.send_header("Content-Length", "9")
                self.end_headers()
                if not head_only:
                    self.wfile.write(b"Not Found")

        def do_HEAD(self) -> None:  # noqa: N802
            self._serve(head_only=True)

        def do_GET(self) -> None:  # noqa: N802
            self._serve(head_only=False)

    server = ThreadingHTTPServer(("127.0.0.1", 0), _FixtureHandler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with tempfile.TemporaryDirectory(prefix="asky-verify-release-") as tmp:
            fixture_cask = Path(tmp) / "asky.rb"
            fixture_cask.write_text(
                f'''cask "asky" do
  version "9.9.9"
  sha256 "{good_sha}"
  url "http://127.0.0.1:{port}/releases/download/v#{{version}}/Asky-#{{version}}-macos-arm64.dmg"
  auto_updates true
end
''',
                encoding="utf-8",
            )
            spec = parse_cask(fixture_cask)

            # 1. Valid HTTP 200 + Content-Length + exact SHA-256 + sidecar match
            ok_res = verify_release(spec, tag="v9.9.9", min_bytes=32 * 1024, check_sidecar=True)
            if not ok_res.ok or ok_res.actual_sha256 != good_sha or ok_res.streamed_bytes != len(synthetic_dmg):
                raise RuntimeError(f"Dry-run case 1 (valid release) failed: {ok_res}")

            # 2. PM-291 404 feed-before-artifact detection
            res_404 = verify_release(
                spec,
                tag="v9.9.9",
                override_url=f"http://127.0.0.1:{port}/releases/download/v9.9.9/missing.dmg",
                min_bytes=32 * 1024,
            )
            if res_404.ok or res_404.http_status != 404:
                raise RuntimeError(f"Dry-run case 2 (PM-291 404 guard) failed to reject missing asset: {res_404}")

            # 3. Undersized / HTML error body masquerading as HTTP 200
            res_tiny = verify_release(
                spec,
                tag="v9.9.9",
                override_url=f"http://127.0.0.1:{port}/releases/download/v9.9.9/tiny.dmg",
                min_bytes=32 * 1024,
            )
            if res_tiny.ok or not any("below minimum" in e for e in res_tiny.errors):
                raise RuntimeError(f"Dry-run case 3 (Content-Length threshold) failed: {res_tiny}")

            # 4. SHA-256 mismatch detection
            tampered_spec = CaskSpec(
                path=spec.path,
                version=spec.version,
                sha256="0" * 64,
                raw_url=spec.raw_url,
                resolved_url=spec.resolved_url,
                auto_updates=True,
            )
            res_hash = verify_release(tampered_spec, tag="v9.9.9", min_bytes=32 * 1024)
            if res_hash.ok or not any("SHA-256 mismatch" in e for e in res_hash.errors):
                raise RuntimeError(f"Dry-run case 4 (SHA-256 parity) failed: {res_hash}")

            # 5. Tag vs Cask version drift detection
            res_tag = verify_release(spec, tag="v9.9.10", min_bytes=32 * 1024)
            if res_tag.ok or not any("Tag/Cask version mismatch" in e for e in res_tag.errors):
                raise RuntimeError(f"Dry-run case 5 (tag drift guard) failed: {res_tag}")
    finally:
        server.shutdown()
        server.server_close()

    return {
        "ok": True,
        "mode": "dry-run",
        "cask": asdict(repo_spec),
        "checks_passed": [
            "cask_syntax_and_url_interpolation",
            "http_200_and_exact_sha256_stream_parity",
            "pm291_http_404_missing_artifact_guard",
            "content_length_minimum_size_guard",
            "tampered_sha256_detection",
            "tag_vs_cask_version_drift_guard",
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Verify remote GitHub Release DMG reachability, size sanity, and Homebrew Cask SHA-256 parity."
    )
    parser.add_argument("--cask", type=Path, default=DEFAULT_CASK, help="Path to Homebrew Cask (default: Casks/asky.rb)")
    parser.add_argument("--tag", type=str, help="Expected release git tag (e.g. v0.4.6) to verify against Cask version")
    parser.add_argument("--url", type=str, help="Optional override DMG URL to probe instead of Cask URL")
    parser.add_argument(
        "--min-bytes",
        type=int,
        default=DEFAULT_MIN_BYTES,
        help=f"Minimum expected DMG byte size (default: {DEFAULT_MIN_BYTES})",
    )
    parser.add_argument(
        "--max-bytes",
        type=int,
        default=DEFAULT_MAX_BYTES,
        help=f"Maximum expected DMG byte size (default: {DEFAULT_MAX_BYTES})",
    )
    parser.add_argument("--timeout", type=float, default=30.0, help="Per-request HTTP timeout in seconds (default: 30)")
    parser.add_argument("--check-sidecar", action="store_true", help="Also verify remote <dmg>.sha256 sidecar file")
    parser.add_argument("--dry-run", action="store_true", help="Validate Cask syntax and run offline loopback self-tests")
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON output")
    args = parser.parse_args()

    cask_path = args.cask.resolve()
    try:
        if args.dry_run:
            report = run_dry_run_self_test(cask_path)
            if args.json:
                print(json.dumps(report, ensure_ascii=False, indent=2))
            else:
                cask_info = report["cask"]
                print(
                    f"PASS [dry-run]: parsed {cask_path.relative_to(ROOT) if cask_path.is_relative_to(ROOT) else cask_path} "
                    f"(version={cask_info['version']}, url={cask_info['resolved_url']}) "
                    f"and verified {len(report['checks_passed'])} release guards"
                )
            return 0

        spec = parse_cask(cask_path)
        result = verify_release(
            spec,
            tag=args.tag,
            override_url=args.url,
            min_bytes=args.min_bytes,
            max_bytes=args.max_bytes,
            timeout=args.timeout,
            check_sidecar=args.check_sidecar,
        )
    except ValueError as exc:
        if args.json:
            print(json.dumps({"ok": False, "errors": [str(exc)]}, ensure_ascii=False, indent=2))
        else:
            print(f"FAIL: {exc}", file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps(asdict(result), ensure_ascii=False, indent=2))
    elif result.ok:
        print(
            f"PASS: {result.tag} DMG verified (HTTP {result.http_status}, "
            f"{result.streamed_bytes:,} bytes, sha256={result.actual_sha256})"
        )
    else:
        print(f"FAIL: release verification failed for {result.tag} ({result.url}):", file=sys.stderr)
        for err in result.errors:
            print(f"  - {err}", file=sys.stderr)
    return 0 if result.ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
