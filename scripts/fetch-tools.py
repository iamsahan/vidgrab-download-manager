#!/usr/bin/env python3
"""Downloads the tools pinned in tools.lock.json, verifies their SHA-256, and installs them
into build/tools/bin for bundling into VidGrab.app.

A file whose checksum doesn't match the lock file is deleted and the build stops. Downloads
are cached in build/tools-cache, so later builds work offline.

Usage: scripts/fetch-tools.py
"""
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOCK = os.path.join(ROOT, "tools.lock.json")
CACHE = os.path.join(ROOT, "build", "tools-cache")
OUT = os.path.join(ROOT, "build", "tools")
BIN = os.path.join(OUT, "bin")
MAX_BYTES = 300 * 1024 * 1024


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def download(url, dest):
    if not url.startswith("https://"):
        sys.exit(f"refusing non-HTTPS URL: {url}")
    partial = dest + ".part"
    request = urllib.request.Request(url, headers={"User-Agent": "VidGrab-build"})
    with urllib.request.urlopen(request, timeout=120) as response, open(partial, "wb") as out:
        total = 0
        while chunk := response.read(1 << 20):
            total += len(chunk)
            if total > MAX_BYTES:
                sys.exit(f"{url} is larger than {MAX_BYTES} bytes")
            out.write(chunk)
    os.replace(partial, dest)


def fetch(name, tool):
    os.makedirs(CACHE, exist_ok=True)
    cached = os.path.join(CACHE, f"{name}-{tool['version']}-{os.path.basename(tool['url'])}")
    if not (os.path.exists(cached) and sha256(cached) == tool["sha256"]):
        print(f"downloading {name} {tool['version']}")
        download(tool["url"], cached)
    actual = sha256(cached)
    if actual != tool["sha256"]:
        os.remove(cached)
        sys.exit(f"CHECKSUM MISMATCH for {name}: expected {tool['sha256']}, got {actual}")
    return cached


def install(name, tool, cached):
    target = os.path.join(BIN, tool["install"])
    if tool["archive"] == "zip":
        with zipfile.ZipFile(cached) as archive:
            # Take only the one named binary; never extract arbitrary paths from the archive.
            if tool["member"] not in archive.namelist():
                sys.exit(f"{name}: {tool['member']} not found in archive")
            with archive.open(tool["member"]) as source, open(target, "wb") as out:
                shutil.copyfileobj(source, out)
    else:
        shutil.copyfile(cached, target)
    os.chmod(target, stat.S_IRWXU | stat.S_IRGRP | stat.S_IXGRP | stat.S_IROTH | stat.S_IXOTH)
    result = subprocess.run([target, *tool["versionArgs"]], capture_output=True, text=True, timeout=120)
    first = (result.stdout or result.stderr).strip().splitlines()[:1]
    if result.returncode != 0 or not first:
        sys.exit(f"{name} failed to run: {result.stderr.strip()}")
    print(f"  {tool['install']}: {first[0]}")


def main():
    with open(LOCK) as handle:
        lock = json.load(handle)
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(BIN)
    for name, tool in lock.items():
        install(name, tool, fetch(name, tool))
    # The app reads this to show bundled versions and decide whether yt-dlp needs updating.
    manifest = {name: {"version": tool["version"], "license": tool["license"], "source": tool["source"]} for name, tool in lock.items()}
    with open(os.path.join(BIN, "versions.json"), "w") as handle:
        json.dump(manifest, handle, indent=2)
    write_notices(lock)
    print(f"tools ready in {BIN}")


def write_notices(lock):
    lines = [
        "VidGrab includes these third-party programs, unmodified, in Contents/Resources/bin.",
        "Each is a separate program run by VidGrab; each keeps its own license.",
        "",
    ]
    for name, tool in lock.items():
        lines += [
            f"{name} {tool['version']}",
            f"  License: {tool['license']}",
            f"  Source:  {tool['source']}",
            f"  Binary:  {tool['url']}",
            f"  SHA-256: {tool['sha256']}",
            "",
        ]
    lines += [
        "ffmpeg in this build is licensed under the GNU GPL version 3 or later. You may obtain",
        "the corresponding source code from the source location above; the exact build",
        "configuration is listed on the build page. License texts: https://www.gnu.org/licenses/gpl-3.0.html,",
        "https://unlicense.org, https://github.com/denoland/deno/blob/main/LICENSE.md",
    ]
    with open(os.path.join(OUT, "THIRD_PARTY_NOTICES.txt"), "w") as handle:
        handle.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
