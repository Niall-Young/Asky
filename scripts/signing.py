"""Shared signing for release packaging and local installed bundles."""
from pathlib import Path
import argparse
import plistlib
import re
import subprocess

RELEASE_IDENTITY = 'Developer ID Application: Niall Young (V8GVW783CK)'
DEFAULT_IDENTITY = RELEASE_IDENTITY
PLUGIN_RUNTIME = Path('Contents/XPCServices/AskyPluginRuntime.xpc')


def check_identity(identity):
    if identity == '-':
        raise SystemExit('Ad-hoc signing is disabled: use a persistent code-signing identity.')
    result = subprocess.check_output(['security', 'find-identity', '-v', '-p', 'codesigning'], text=True)
    for line in result.splitlines():
        match = re.search(r'\b([0-9A-F]{40}) "([^"]+)"', line)
        if match and (identity == match[2] or identity.upper() == match[1]):
            return match[2]
    raise SystemExit(f'Signing identity unavailable: {identity}. Install the certificate and private key '
                     'or supply an existing certificate name/SHA-1 with --signing-identity.')


def sign_bundle(app, identity=DEFAULT_IDENTITY):
    name = check_identity(identity)
    timestamp = '--timestamp' if name.startswith('Developer ID Application:') else '--timestamp=none'
    repo = Path(__file__).resolve().parent.parent
    sign = ['codesign', '--force', '--sign', identity, timestamp, '--options', 'runtime']
    for executable_name in ('asky-mcp', 'kulahere-mcp', 'asky-ocr'):
        executable = app / 'Contents/MacOS' / executable_name
        if executable.exists() and not executable.is_symlink():
            subprocess.run([*sign, str(executable)], check=True)
    # Xcode can add get-task-allow even to Release builds. Seal the sandboxed service first.
    runtime = app / PLUGIN_RUNTIME
    if runtime.is_symlink():
        raise SystemExit(f'Refusing to sign a symlinked plugin runtime: {runtime}')
    if runtime.is_dir():
        subprocess.run([*sign, '--entitlements', str(repo / 'PluginService/Runtime.entitlements'),
                        str(runtime)], check=True)
    subprocess.run([*sign, '--entitlements', str(repo / 'App/Asky.entitlements'), str(app)], check=True)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', '--verbose=2', str(app)], check=True)


def verify_release_entitlements(app):
    runtime = app / PLUGIN_RUNTIME
    if not runtime.is_dir():
        raise SystemExit(f'Missing plugin runtime: {runtime}')
    for bundle in (runtime, app):
        data = subprocess.check_output(['codesign', '--display', '--entitlements', '-', '--xml', str(bundle)])
        if not data.strip():
            raise SystemExit(f'Missing signed entitlements: {bundle}')
        entitlements = plistlib.loads(data)
        if entitlements.get('com.apple.security.get-task-allow'):
            raise SystemExit(f'Release signature allows debugging (get-task-allow): {bundle}')
        if bundle == runtime and entitlements.get('com.apple.security.app-sandbox') is not True:
            raise SystemExit(f'Plugin runtime must be sandboxed: {runtime}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Sign an Asky bundle with a persistent identity')
    parser.add_argument('app', type=Path)
    parser.add_argument('--signing-identity', default=DEFAULT_IDENTITY)
    args = parser.parse_args()
    sign_bundle(args.app, args.signing_identity)
