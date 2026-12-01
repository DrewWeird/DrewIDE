#!/usr/bin/env python3
"""Portable VSIX checks for extensions/fetch.sh (macOS and Windows Git Bash alike).

  vsix.py verify <file.vsix> <publisher.name> <version> <target-platform>
      Fails (exit 1, message on stderr) unless the package is the expected extension and version,
      was built for the target platform (or is universal), and actually contains its code:
      the main/browser entry file plus anything that entry file require()s with a relative path
      (Open VSX has shipped Azure builds whose main.js loader points at a missing dist/ bundle).

  vsix.py digest <file>
      Prints "<sha256> <size-in-bytes>".
"""
import hashlib
import json
import posixpath
import re
import sys
import zipfile

REQUIRE_RE = re.compile(r"""require\(\s*['"](\.{1,2}/[^'"]+)['"]\s*\)""")


def fail(message):
    sys.stderr.write(f"ERROR: {message}\n")
    sys.exit(1)


def resolve(names, path):
    """Returns the zip entry a Node require() of `path` would load, or None."""
    for candidate in (path, path + ".js", posixpath.join(path, "index.js")):
        if candidate in names:
            return candidate
    return None


def verify(vsix, ext_id, version, target):
    label = f"{ext_id}@{version}"
    try:
        z = zipfile.ZipFile(vsix)
    except zipfile.BadZipFile:
        fail(f"{label}: not a valid VSIX (zip) file")
    names = set(z.namelist())

    if "extension/package.json" not in names:
        fail(f"{label}: no extension/package.json in VSIX")
    pkg = json.loads(z.read("extension/package.json").decode("utf-8-sig"))
    actual_id = f"{pkg.get('publisher', '')}.{pkg.get('name', '')}".lower()
    if actual_id != ext_id.lower():
        fail(f"{label}: VSIX contains a different extension ({actual_id})")
    if not str(pkg.get("version", "")).startswith(version.split("-")[0]):
        fail(f"{label}: VSIX version mismatch (package says {pkg.get('version')})")

    # Platform: a platform-specific build for another OS installs fine but ships the wrong
    # native binaries (e.g. a Linux 'pet' tool inside the macOS Python extension).
    manifest = z.read("extension.vsixmanifest").decode("utf-8-sig") if "extension.vsixmanifest" in names else ""
    m = re.search(r'TargetPlatform="([^"]+)"', manifest)
    built_for = m.group(1) if m else "universal"
    if built_for not in ("universal", target):
        fail(f"{label}: built for {built_for}, but this build targets {target}")

    for key in ("main", "browser"):
        main = pkg.get(key)
        if not main:
            continue
        entry = resolve(names, posixpath.normpath(posixpath.join("extension", main)))
        if not entry:
            fail(f"{label}: entry file '{main}' missing from package (broken build)")
        source = z.read(entry)
        if len(source) > 64 * 1024:
            continue  # a real bundle, not a tiny loader
        for req in sorted(set(REQUIRE_RE.findall(source.decode("utf-8", "replace")))):
            target_path = posixpath.normpath(posixpath.join(posixpath.dirname(entry), req))
            if not resolve(names, target_path):
                fail(f"{label}: '{entry[len('extension/'):]}' requires '{req}', which is missing (broken build)")
    print(f"{built_for}")


def digest(path):
    h = hashlib.sha256()
    size = 0
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
            size += len(chunk)
    print(f"{h.hexdigest()} {size}")


if __name__ == "__main__":
    args = sys.argv[1:]
    if len(args) == 5 and args[0] == "verify":
        verify(*args[1:])
    elif len(args) == 2 and args[0] == "digest":
        digest(args[1])
    else:
        sys.stderr.write(__doc__)
        sys.exit(2)
