"""Stage shared resources for native regression executables."""
import atexit
import os
import platform
import tempfile
import shutil
from pathlib import Path


def isolated_environment(base=None):
    """Keep the home alive until the runner and all its synchronous children finish."""
    directory = tempfile.TemporaryDirectory(prefix="asky-regression-")
    atexit.register(directory.cleanup)
    home = directory.name
    return dict(os.environ if base is None else base, HOME=home, CFFIXED_USER_HOME=home,
                TMPDIR=home + "/", XDG_CACHE_HOME=home, ASKY_ISOLATED_CREDENTIALS="1")


def copy_core_resources(products, destination):
    source = products / "KulaCore_Contracts.bundle"
    if not source.is_dir():
        raise SystemExit("Build the Debug app first: KulaCore_Contracts.bundle is missing.")
    destination.mkdir(parents=True, exist_ok=True)
    shutil.copytree(source, destination / source.name, dirs_exist_ok=True)
    if destination.name == "Resources":
        font_dir = Path("ThirdParty/DINish")
        shutil.copytree(products / "Asky.app/Contents/Resources" / font_dir,
                        destination / font_dir, dirs_exist_ok=True)


def built_app_link_args(root, derived_data, products, sources, test_files):
    """Reuse precompiled Asky Debug .o files when up-to-date, falling back to full source compilation."""
    root = Path(root)
    derived_data = Path(derived_data)
    products = Path(products)
    objects = derived_data / "Build/Intermediates.noindex/Asky.build/Debug/Asky.build/Objects-normal" / platform.machine()
    links = objects / "Asky.LinkFileList"
    app = products / "Asky.app/Contents/MacOS/Asky"
    if links.exists() and app.exists() and all(Path(p).stat().st_mtime <= app.stat().st_mtime for p in sources):
        staged_dir = derived_data / "staged-tests"
        staged_dir.mkdir(parents=True, exist_ok=True)
        staged_tests = []
        for test_file in test_files:
            src = Path(test_file)
            text = src.read_text(encoding="utf-8")
            if "@testable import Asky" in text or "\nimport Asky\n" in text or text.startswith("import Asky\n"):
                staged_tests.append(str(src))
            else:
                dst = staged_dir / src.name
                # Multiple offscreen suites compile the same helpers. Rewriting an
                # unchanged source invalidates swiftc's in-progress input check.
                staged = "@testable import Asky\n" + text
                if not dst.exists() or dst.read_text(encoding="utf-8") != staged:
                    dst.write_text(staged, encoding="utf-8")
                staged_tests.append(str(dst))
        link_objs = [p for p in links.read_text().splitlines() if Path(p).name != "AskyApp.o"]
        return True, ["-D", "ASKY_TEST_BUILT_APP", "-I", str(objects)] + link_objs + staged_tests
    return False, (
        [str(p) for p in sources]
        + [str(p) for p in test_files]
        + [str(p) for p in sorted(products.glob("*.o"))]
    )
