#!/usr/bin/env bash
# Works with the Bash shipped with macOS. Run from any directory in a checkout.
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: scripts/verify.sh [--quick | --device | --simulator-only | --scan-only]
  default           Scan, test, verify XcodeGen output and build for iOS Simulator.
  --quick           Scan and test; reuse the generated project when available.
  --device          Also build for generic iOS devices without code signing.
  --simulator-only  Scan, generate and run just the strict simulator build (CI).
  --scan-only       Check tracked files without requiring Xcode.
HELP
}

if (( $# > 1 )); then usage >&2; exit 2; fi
mode=${1-}
case "$mode" in
    ""|--quick|--device|--simulator-only|--scan-only) ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."
root=$PWD
work=$(mktemp -d "${TMPDIR:-/tmp}/signa-verify.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
work=$(cd "$work" && pwd -P)

echo "==> Checking tracked files"
python3 - "$work/src" "$mode" <<'PY'
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

def git(*args):
    return subprocess.check_output(["git", *args])

def files(*args):
    return {Path(os.fsdecode(p)) for p in git("ls-files", "-z", *args).split(b"\0") if p}

# A public layout allowlist keeps local-only material out without naming it.
inputs = {"SignaApp", "SignaLiveActivity", "SignaSubstrate", "SignaAppTests", "Packages", "project.yml"}
public = inputs | {"scripts", ".github", ".gitignore", ".gitattributes", "LICENSE"}
docs = re.compile(r"(?:README(?:_[A-Z]{2})?|CONTRIBUTING|CODE_OF_CONDUCT|SECURITY|LICENSE|"
                  r"CHANGELOG|ARCHITECTURE|PRIVACY|THIRD_PARTY_NOTICES)\.md", re.I)
private_path = re.compile(
    r"(?:^|/)(?:xcuserdata|DerivedData|\.build|\.swiftpm)(?:/|$)|"
    r"(?:^|[./])(?:env|secrets?|credentials|local|private)(?:[./]|$)|"
    r"\.(?:ipa|p12|pfx|mobileprovision|provisionprofile|ds_store|xcuserstate|p8|key|pem|cer|keychain(?:-db)?)$", re.I)
modern = re.compile(rb"(?i)(?<![a-f0-9])[a-f0-9]{8}-[a-f0-9]{16}(?![a-f0-9])")
legacy = re.compile(rb"(?i)(?<![a-f0-9])[a-f0-9]{40}(?![a-f0-9])")
team = re.compile(rb"""(?i)\bDEVELOPMENT_TEAM\b["']?\s*(?:\[[^\]]+\]\s*)?[=:]""")
key = re.compile(rb"(?i)\bBEGIN\s+(?:[A-Z0-9]+\s+)*PRIVATE KEY\b")
identifier = re.compile(rb"(?i)\b(?:[a-z0-9_-]+\.)+[a-z0-9_-]+\b")

def violation(path, line):
    test = "Tests" in path.parts or "SignaAppTests" in path.parts
    for value in modern.findall(line):
        if value.startswith(b"00000000-"):
            continue
        # Negative tests use a non-hardware prefix and a zero serial.
        if test and not value.startswith(b"0000") and value.endswith(b"-" + b"0" * 16):
            continue
        return "device identifier"
    for match in legacy.finditer(line):
        # Distinguish lockfile pins and documented upstream commits from device IDs.
        prefix = line[:match.start()].strip()
        if path.name == "Package.resolved" and re.fullmatch(rb'"revision"\s*:\s*"', prefix):
            continue
        if path.name == "THIRD_PARTY_NOTICES.md" and prefix.startswith((b"- Vendored commit:", b"- Source:")):
            continue
        if test and match.group().lower() == (b"0123456789abcdef" * 3)[:40]:
            continue
        return "legacy device identifier"
    for match in team.finditer(line):
        if not (path.name.startswith("README") and line[match.end():].startswith(b"<YOUR_TEAM>")):
            return "signing team assignment"
    if key.search(line):
        return "private key"
    if re.search(rb"/(?:Users|home)/[^/\s]+/", line):
        return "local home directory"
    if b"spike" in line.lower():
        for value in identifier.findall(line.lower()):
            # Only a matching installer suite may use a neutral test domain.
            if (test and re.fullmatch(rb"app\.[a-z]+\.spike", value)
                    and path.name.lower() == value.split(b".")[1].decode() + "installtests.swift"):
                continue
            if b"spike" in value:
                return "personal development identifier"

def check(path, data):
    for number, line in enumerate(data.splitlines(), 1):
        reason = violation(path, line)
        if reason:
            sys.exit(f"Privacy check failed: {str(path)!r}:{number}: {reason} (value redacted)")

tracked = files("--cached")
changed = files("--modified")
for path in sorted(tracked):
    allowed_root = path.parts[0] in public or docs.fullmatch(str(path))
    unknown_doc = path.suffix.lower() == ".md" and not docs.fullmatch(path.name)
    hidden = any(part.startswith(".") and part not in public for part in path.parts)
    if (not allowed_root or unknown_doc or hidden or private_path.search(str(path))
            or path.is_symlink() or violation(path, os.fsencode(path))):
        sys.exit("Privacy check failed: unexpected tracked file. Review git ls-files.")
    # Do not let an unstaged edit hide sensitive bytes still present in the index.
    if path in changed:
        check(path, git("show", ":" + str(path)))
    if path.is_file():
        check(path, path.read_bytes())
print(f"Privacy check passed ({len(tracked)} tracked files).")

# Work on a disposable copy, including new source files but excluding ignored builds.
if sys.argv[2] != "--scan-only":
    dest = Path(sys.argv[1])
    for path in sorted(tracked | files("--others", "--exclude-standard", "--", *inputs)):
        if path.parts[0] not in inputs or not path.exists():
            continue
        if path.is_symlink() or not path.is_file():
            sys.exit("Unexpected non-regular build input")
        (dest / path).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dest / path)
PY
if [[ "$mode" == --scan-only ]]; then exit 0; fi

cd "$work/src"
mkdir -p "$work/tmp" "$work/packages" "$work/home"
# Keep SwiftPM manifest databases and Xcode preferences out of the user profile.
export HOME="$work/home" CFFIXED_USER_HOME="$work/home"
export TMPDIR="$work/tmp"
export CLANG_MODULE_CACHE_PATH="$work/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$work/modules"

project=Signa.xcodeproj
scheme=xcshareddata/xcschemes/SignaAppTests.xcscheme
if [[ "$mode" == --quick && -f "$root/$project/project.pbxproj" && -f "$root/$project/$scheme" ]]; then
    mkdir -p "$project/xcshareddata/xcschemes"
    cp "$root/$project/project.pbxproj" "$project/"
    cp "$root/$project/$scheme" "$project/$scheme"
else
    echo "==> Generating and checking the Xcode project"
    xcodegen generate
    plutil -lint "$project/project.pbxproj"
    for plist in SignaApp/App/Info.plist SignaLiveActivity/Info.plist; do
        if ! cmp -s "$root/$plist" "$plist"; then
            echo "Generated $plist differs. Run xcodegen generate and review the changes." >&2
            exit 1
        fi
    done
fi

# Reuse only local dependency objects, never a previous build or its checkout.
repos="$root/Packages/SignaEngine/.build/repositories"
if [[ -d "$repos" && ! -L "$repos" ]]; then
    cp -cR "$repos" "$work/packages/repositories"
fi
pins="$project/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$pins"
cp Packages/SignaEngine/Package.resolved "$pins/"

xcode() {
    xcodebuild -project "$project" -derivedDataPath "$work/DerivedData" \
        -clonedSourcePackagesDirPath "$work/packages" -packageCachePath "$work/cache" \
        -skipPackageUpdates -disableAutomaticPackageResolution \
        CODE_SIGNING_ALLOWED=NO "$@"
}

if [[ "$mode" != --simulator-only ]]; then
    for package in SignaCore SignaEngine SignaInstall; do
        echo "==> Testing $package"
        scratch="$work/$package"
        if [[ "$package" == SignaEngine ]]; then scratch="$work/packages"; fi
        swift test --package-path "Packages/$package" --scratch-path "$scratch" \
            --cache-path "$work/cache" --config-path "$work/config" \
            --security-path "$work/security" --disable-automatic-resolution
    done
    echo "==> Testing SignaAppTests"
    xcode -scheme SignaAppTests -destination "platform=macOS,arch=$(uname -m)" test
fi

build() {
    echo "==> Strict build: $1"
    xcode -scheme Signa -configuration Debug -destination "generic/platform=$1" \
        SWIFT_STRICT_CONCURRENCY=complete SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build
}

if [[ "$mode" != --quick ]]; then build 'iOS Simulator'; fi
if [[ "$mode" == --device ]]; then build 'iOS'; fi
echo "Verification passed."
