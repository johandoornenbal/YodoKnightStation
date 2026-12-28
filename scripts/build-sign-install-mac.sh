#!/usr/bin/env bash
# Build, test, ad-hoc sign, and install YodoKnightStation for Apple Silicon.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_dir="$(cd "$script_dir/.." && pwd)"
install_only=false
bundle=""
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<'HELP'
Usage:
  bash scripts/build-sign-install-mac.sh [extra CMake configure arguments]
  bash scripts/build-sign-install-mac.sh --install-only "/path/to/YodoKnightStation.vst3"

Installs YodoKnightStation.vst3 and, when needed, Knight Station.vst3 in:
  ~/Library/Audio/Plug-Ins/VST3/

Uses an existing Apple Silicon Knight Station in the user, system or selected
install directory. If Knight Station is missing, builds it from pinned upstream
source. This also applies in --install-only mode.

Requires an Apple Silicon Mac. Source builds require Xcode Command Line
Tools and CMake 3.22+. Fetching Knight Station also requires Git and internet access.
Optional: YODO_KNIGHT_STATION_BUILD_DIR and YODO_KNIGHT_STATION_INSTALL_DIR override the directories.
Close your DAW before installing; restart it or rescan plugins afterwards.
HELP
    exit 0
fi
if [[ "${1:-}" == "--install-only" ]]; then
    [[ $# -eq 2 ]] || { echo "Usage: $0 --install-only '/path/to/YodoKnightStation.vst3'" >&2; exit 2; }
    install_only=true
    bundle="$2"
fi
[[ "$(uname -s)" == "Darwin" ]] || { echo "This script requires macOS." >&2; exit 1; }
[[ "$(uname -m)" == "arm64" ]] || { echo "Run from a native Apple Silicon terminal (disable Rosetta)." >&2; exit 1; }
for tool in codesign ditto file; do
    command -v "$tool" >/dev/null || { echo "Missing required tool: $tool" >&2; exit 1; }
done
require_build_tools() {
    local tool
    for tool in cmake "$@"; do
        command -v "$tool" >/dev/null || {
            echo "Missing required tool: $tool. Install Xcode Command Line Tools and CMake 3.22+." >&2
            exit 1
        }
    done
}
if [[ "$install_only" == false ]]; then
    require_build_tools ctest
    build_dir="${YODO_KNIGHT_STATION_BUILD_DIR:-$project_dir/build-mac}"
    cmake -S "$project_dir" -B "$build_dir" -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=ON \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=11.0 "$@"
    cmake --build "$build_dir" --config Release --parallel 3
    ctest --test-dir "$build_dir" -C Release --output-on-failure
    bundle="$build_dir/YodoKnightStation_artefacts/Release/VST3/YodoKnightStation.vst3"
fi
[[ -d "$bundle/Contents" ]] || { echo "VST3 bundle not found: $bundle" >&2; exit 1; }
[[ -f "$bundle/Contents/MacOS/YodoKnightStation" ]] || { echo "Not a YodoKnightStation macOS VST3 bundle: $bundle" >&2; exit 1; }
install_dir="${YODO_KNIGHT_STATION_INSTALL_DIR:-$HOME/Library/Audio/Plug-Ins/VST3}"
mkdir -p "$install_dir"
staging="$(mktemp -d "$install_dir/.YodoKnightStation-install.XXXXXX")"
destination="$install_dir/YodoKnightStation.vst3"
cleanup() {
    if [[ "$installed" != true && "$station_added" == true ]]; then
        if ! mv "$station_destination" "$staging/Knight Station.vst3"; then
            echo "Knight Station remains installed at: $station_destination" >&2
        fi
    fi
    if [[ -d "$staging/previous.vst3" ]]; then
        if [[ ! -e "$destination" && ! -L "$destination" ]]; then
            if ! mv "$staging/previous.vst3" "$destination"; then
                echo "Could not restore the previous installation. Backup retained at: $staging" >&2
                return
            fi
        else
            # After a successful install, the new destination replaces the backup.
            if [[ "$installed" != true ]]; then
                echo "Previous installation retained at: $staging/previous.vst3" >&2
                return
            fi
        fi
    fi
    rm -rf "$staging"
}
installed=false
station_destination="$install_dir/Knight Station.vst3"
station_added=false
trap cleanup EXIT

has_arm64_station() {
    local binary="$1/Contents/MacOS/Knight Station"
    local description
    [[ -f "$binary" ]] || return 1
    description="$(file -b -L "$binary")" || return 1
    [[ "$description" == *Mach-O* && "$description" == *arm64* ]]
}

needs_station=true
for existing in "$station_destination" \
    "$HOME/Library/Audio/Plug-Ins/VST3/Knight Station.vst3" \
    "/Library/Audio/Plug-Ins/VST3/Knight Station.vst3"; do
    if has_arm64_station "$existing"; then
        printf 'Using installed Knight Station: %s\n' "$existing"
        needs_station=false
        break
    fi
done

if [[ "$needs_station" == true ]]; then
    require_build_tools git
    if [[ -e "$station_destination" || -L "$station_destination" ]]; then
        echo "Move the existing incompatible Knight Station bundle out of the install directory first: $station_destination" >&2
        exit 1
    fi

    station_revision=0e1642f9957eb077c5dab177e731130a25dfdfb6
    station_source="$staging/station-source"
    station_build="$staging/station-build"
    git init --quiet "$station_source"
    git -C "$station_source" fetch --quiet --depth 1 https://github.com/knightsnare/knight-station.git "$station_revision"
    git -C "$station_source" checkout --quiet --detach FETCH_HEAD
    cmake -S "$station_source" -B "$station_build" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=11.0
    cmake --build "$station_build" --config Release --target KnightStation_VST3 --parallel 3
    station_bundle="$station_build/KnightStation_artefacts/Release/VST3/Knight Station.vst3"
    has_arm64_station "$station_bundle" || { echo "Knight Station arm64 VST3 build not found: $station_bundle" >&2; exit 1; }
    ditto "$station_bundle" "$staging/Knight Station.vst3"
    mkdir -p "$staging/Knight Station.vst3/Contents/Resources"
    cp "$station_source/LICENSE" "$station_source/ARTWORK-LICENSE.md" "$staging/Knight Station.vst3/Contents/Resources/"
    codesign --force --deep --sign - "$staging/Knight Station.vst3"
    codesign --verify --deep --strict "$staging/Knight Station.vst3"
fi

ditto "$bundle" "$staging/YodoKnightStation.vst3"
codesign --force --deep --sign - "$staging/YodoKnightStation.vst3"
codesign --verify --deep --strict "$staging/YodoKnightStation.vst3"

if [[ "$needs_station" == true ]]; then
    mv "$staging/Knight Station.vst3" "$station_destination"
    station_added=true
fi
if [[ -e "$destination" ]]; then mv "$destination" "$staging/previous.vst3"; fi
mv "$staging/YodoKnightStation.vst3" "$destination"
installed=true
if [[ "$station_added" == true ]]; then
    printf 'Installed Knight Station: %s\n' "$station_destination"
fi
printf 'Installed YodoKnightStation: %s\nRestart or rescan plugins in your VST3 DAW.\n' "$destination"
