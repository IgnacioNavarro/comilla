#!/bin/bash
# Install for the current user. Never stop a running app or change a privacy setting.
set -euo pipefail
cd "$(dirname "$0")/.."

usage='Usage: Scripts/install.sh [en|en-lm|beta]'
case "${1:-en}" in
    en|en-lm|beta) mode=${1:-en} ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
esac
if (( $# > 1 )); then echo "$usage" >&2; exit 2; fi

folder="${HOME:?}/Applications"
destination="$folder/Comilla.app"
previous=""
identifier=$(plutil -extract CFBundleIdentifier raw -o - Resources/Info.plist)
for candidate in "$destination" "$folder/Silent Prompt.app"; do
    if [[ -L "$candidate" ]]; then
        echo "Move the link at $candidate before installing." >&2
        exit 1
    fi
    if [[ ! -e "$candidate" ]]; then continue; fi
    if [[ -n "$previous" ]]; then
        echo "Found both apps. Keep one copy in $folder and try again." >&2
        exit 1
    fi
    plist="$candidate/Contents/Info.plist"
    if [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null)" != "$identifier" ]]; then
        echo "A different app is at $candidate. No changes made." >&2
        exit 1
    fi
    previous="$candidate"
    executable=$(plutil -extract CFBundleExecutable raw -o - "$plist")
    export COMILLA_MODEL_SOURCE="$previous/Contents/Resources/Models"
done

check_stopped() {
    # Match the exact path. pgrep treats an app path as a regular expression.
    # shellcheck disable=SC2009
    if [[ -n "$previous" ]] && ps -ww -axo comm= | grep -Fx "$previous/Contents/MacOS/$executable" >/dev/null; then
        echo "Keep any pending text. Quit $(basename "$previous" .app) from its menu, then run this command again." >&2
        exit 1
    fi
}

check_stopped
Scripts/build.sh "$mode"
app=.build/Comilla.app
if [[ "$mode" == en && -n "$previous" && -f "$previous/Contents/Resources/Models/es.safetensors" ]]; then
    echo "The release includes English only. Your previous app with Spanish will be in the backup."
fi

mkdir -p "$folder"
stage=$(mktemp -d "$folder/.comilla.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Comilla.app"
codesign --verify --deep --strict "$stage/Comilla.app"
check_stopped
if [[ -n "$previous" ]]; then
    backup="$(mktemp -d "$PWD/.build/backup.XXXXXX")/$(basename "$previous").backup"
    mv "$previous" "$backup"
    echo "Previous app saved in $backup"
fi
if [[ -e "$destination" || -L "$destination" ]] || ! mv "$stage/Comilla.app" "$destination"; then
    if [[ -n "$previous" && ! -e "$previous" ]]; then mv "$backup" "$previous"; fi
    echo "Could not install Comilla at $destination." >&2
    exit 1
fi
echo "Installed $destination"
echo "Run open ~/Applications/Comilla.app to launch it."
