#!/usr/bin/env bash
# Build the OsiriX bundle and run it in a disposable synthetic viewer.
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
sdk="${OSIRIX_SDK:-/Applications/OsiriX MD.app/Contents/Frameworks}"
sdk="$(cd "$sdk" && pwd)"
bundle="$PWD/build/Products/AnySeg.osirixplugin"

python3 script/build.py --host osirix --sdk "$sdk"
xcrun swiftc -parse-as-library -swift-version 6 Plugin/Sources/MaskVolume.swift \
    Plugin/Tests/MaskVolumeTests.swift -o build/check-volume
build/check-volume

# OsiriXAPI uses @executable_path/../Frameworks. Keep the host and its
# Application Support folder private to this run. Never restart OsiriX MD.
testdir="$(mktemp -d "$PWD/build/OsiriXTest.XXXXXX")"
trap 'rm -rf "$testdir"' EXIT
mkdir -p "$testdir"/{Frameworks,MacOS,Home}
ln -s "$sdk/OsiriXAPI.framework" "$testdir/Frameworks/"
host="$testdir/MacOS/AnySegTestHost"
xcrun clang -fobjc-arc -Wl,-export_dynamic -framework Cocoa Plugin/Tests/OsiriXHost.m -o "$host"
export CFFIXED_USER_HOME="$testdir/Home"
args=("$bundle")
if [[ -n "${ANYSEG_WEIGHTS:-}" ]]; then
    digest="$(shasum -a 256 "$ANYSEG_WEIGHTS" | cut -d' ' -f1)"
    if [[ "$digest" != "6064a53ce41cbb6ede8affb1e1071d9bc961992fa5031fa2d85a649f5fae10d7" ]]; then
        echo "Unexpected MedSAM2 checkpoint" >&2
        exit 1
    fi
    model="$CFFIXED_USER_HOME/Library/Application Support/OsiriX/AnySeg/MedSAM2_latest.safetensors"
    mkdir -p "$(dirname "$model")"
    ln -s "$(realpath "$ANYSEG_WEIGHTS")" "$model"
    args+=("$model")
else
    echo "Set ANYSEG_WEIGHTS to a verified local checkpoint to include inference tests."
fi
case "$mode" in
    run|--verify) "$host" "${args[@]}" ;;
    --debug) lldb -- "$host" "${args[@]}" ;;
    *) echo "usage: $0 [--verify|--debug]" >&2; exit 2 ;;
esac
