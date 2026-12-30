"""Validate a HWMonitor release archive without launching it (macOS, Python 3)."""

import hashlib
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import zipfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify(archive, root):
    version, build = (Path(__file__).resolve().parents[1] / "VERSION").read_text().split()
    expected = f"HWMonitor-{version}-arm64.zip"
    require(archive.name == expected, f"expected filename {expected}")
    if os.environ.get("GITHUB_REF_TYPE") == "tag":
        require(os.environ.get("GITHUB_REF_NAME") == "v" + version, "tag differs from VERSION")

    # Reject other apps even if someone has renamed their ZIP. Extract regular
    # files only into a new directory. Never follow links or run the payload.
    with zipfile.ZipFile(archive) as package:
        names = set()
        require(sum(m.file_size for m in package.infolist()) <= 128 * 1024**2, "unexpected ZIP size")
        for member in package.infolist():
            path = Path(member.filename)
            require(path.parts and ".." not in path.parts and not path.is_absolute(), "unsafe ZIP path")
            mode = member.external_attr >> 16
            require(stat.S_IFMT(mode) in (0, stat.S_IFREG, stat.S_IFDIR), "unexpected link or device")
            if path.parts[0] == "__MACOSX":
                continue
            require(path.parts[0] == "HWMonitor.app", f"unexpected bundle: {path.parts[0]}")
            require(str(path).casefold() not in names, f"duplicate path: {path}")
            names.add(str(path).casefold())
            dest = root / path
            if member.is_dir():
                dest.mkdir(parents=True, exist_ok=True)
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                with dest.open("xb") as out:
                    out.write(package.read(member))
                dest.chmod(mode & 0o755)

    app = root / "HWMonitor.app"
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    for key, value in {
        "CFBundleIdentifier": "local.hwmonitor", "CFBundleName": "HWMonitor",
        "CFBundleExecutable": "HWMonitor", "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version, "CFBundleVersion": build,
        "LSMinimumSystemVersion": "14.0",
    }.items():
        require(info.get(key) == value, f"{key} should be {value}, got {info.get(key)!r}")
    for lang in ("en", "ru"):
        require(lang in info.get("CFBundleLocalizations", []), f"{lang} missing in Info.plist")
        strings = contents / "Resources" / (lang + ".lproj") / "InfoPlist.strings"
        subprocess.run(["plutil", "-lint", "-s", strings], check=True)
    binary = contents / "MacOS" / "HWMonitor"
    require(os.access(binary, os.X_OK), "HWMonitor is not executable")
    arch = subprocess.check_output(["lipo", "-archs", binary], text=True).strip()
    require(arch == "arm64", f"unexpected architecture {arch}")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    print(f"OK: {archive.name} · local.hwmonitor · arm64 · {version} ({build})")
    print(f"{hashlib.sha256(archive.read_bytes()).hexdigest()}  {archive.name}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 Tests/verify-package.py <HWMonitor-version-arm64.zip>")
    try:
        with tempfile.TemporaryDirectory() as tmp:
            verify(Path(sys.argv[1]), Path(tmp))
    except (ValueError, OSError, zipfile.BadZipFile, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        sys.exit(f"Invalid package: {error}")
