#!/bin/bash
# Build the app in a staging directory so a failed build keeps the last working copy.
set -euo pipefail
cd "$(dirname "$0")/.."

usage='Usage: Scripts/build.sh [en|en-lm|beta|dmg]'
case "${1:-en}" in
    en|en-lm|beta|dmg) mode=${1:-en} ;;
    -h|--help) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
esac
if (( $# > 1 )); then echo "$usage" >&2; exit 2; fi
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    echo "Use a native Terminal on an Apple silicon Mac." >&2
    exit 1
fi
minimum=$(plutil -extract LSMinimumSystemVersion raw -o - Resources/Info.plist)
IFS=. read -r major minor _ <<< "$(sw_vers -productVersion)"
IFS=. read -r required_major required_minor <<< "$minimum"
if (( major < required_major || (major == required_major && minor < required_minor) )); then
    echo "Comilla needs macOS $minimum or later." >&2
    exit 1
fi
if ! xcrun --find actool >/dev/null 2>&1 || ! xcodebuild -version >/dev/null 2>&1; then
    echo "Install Xcode 26.4 or later. Open it once and select its Command Line Tools." >&2
    exit 1
fi
if ! command -v uv >/dev/null; then
    echo "Install uv first. See https://docs.astral.sh/uv/getting-started/installation/" >&2
    exit 1
fi

echo "Building Comilla $(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
echo "The models have separate terms for research and private study. See docs/models.md."
requirements=Scripts/requirements.txt
app=".build/Comilla.app"
if [[ "$mode" == en-lm ]]; then
    echo "Experimental English language model. For research and private study only."
    requirements=Scripts/requirements-beta.txt
elif [[ "$mode" == beta ]]; then
    echo "Beta build. Spanish recognition is experimental."
    requirements=Scripts/requirements-beta.txt
elif [[ "$mode" == dmg ]]; then
    app=".build/dmg/Comilla.app"
fi
swift package describe >/dev/null
if [[ ! -x .venv/bin/python ]]; then
    uv venv --python 3.12 .venv
fi
MACOSX_DEPLOYMENT_TARGET="$minimum" uv pip install --python .venv/bin/python --only-binary=:all: \
    --require-hashes -r "$requirements"

mkdir -p "$(dirname "$app")"
swift build -c release
stage=$(mktemp -d .build/package.XXXXXX)
trap 'rm -rf "$stage"' EXIT
contents="$stage/Comilla.app/Contents"
mkdir -p "$contents"/{MacOS,Resources/Models,Frameworks}
cp "$(swift build -c release --show-bin-path)/Comilla" "$contents/MacOS/"
cp Resources/Info.plist "$contents/"
cp -R Resources/Licenses "$contents/Resources/"
cp LICENSE "$contents/Resources/Licenses/Comilla.txt"
if [[ "$mode" != beta ]]; then rm "$contents/Resources/Licenses/Spanish.txt"; fi

mlx="$(.venv/bin/python -c 'import mlx.core as m, pathlib; print(pathlib.Path(m.__file__).parent)')"
cp -c "$mlx"/lib/{libmlx.dylib,libjaccl.dylib} "$contents/Frameworks/"
# MLX looks beside its dynamic library. Keep the Metal data in signed resources.
cp -c "$mlx/lib/mlx.metallib" "$contents/Resources/"
ln -sfn ../Resources/mlx.metallib "$contents/Frameworks/mlx.metallib"
clang++ -O3 -std=c++20 "-mmacosx-version-min=$minimum" -I"$mlx/include" -L"$mlx/lib" \
    -Wl,-rpath,@executable_path/../Frameworks -lmlx Engine/*.cpp -o "$contents/MacOS/lipread"
cp Resources/ComillaMark.svg "$contents/Resources/"
xcrun actool "$PWD/Resources/Comilla.icon" --compile "$PWD/$contents/Resources" \
    --platform macosx --target-device mac --minimum-deployment-target "$minimum" \
    --app-icon Comilla --output-partial-info-plist "$PWD/$stage/Icon.plist" \
    --output-format human-readable-text --warnings --notices
for asset in "$contents"/Resources/{Assets.car,Comilla.icns}; do
    [[ -s "$asset" ]] || { echo "Missing icon asset: $asset" >&2; exit 1; }
done

for file in "$contents"/Frameworks/*.dylib "$contents/MacOS/lipread"; do
    codesign --force --sign - "$file"
done
if [[ "$mode" == dmg ]]; then
    cp Resources/English.json "$contents/Resources/"
else
    models=$(.venv/bin/python Scripts/models.py "$mode" --helper "$contents/MacOS/lipread" \
        --reuse-from "${COMILLA_MODEL_SOURCE:-$app/Contents/Resources/Models}")
    read -r -a languages <<< "$models"
    echo "Bundling models: $models"
    for language in "${languages[@]}"; do
        cp -c ".build/models/$language".{txt,safetensors} "$contents/Resources/Models/"
    done
    if [[ "$mode" == en-lm ]]; then
        cp -c .build/models/en.lm.safetensors "$contents/Resources/Models/"
    fi
fi
codesign --force --sign - "$stage/Comilla.app"
codesign --verify --deep --strict "$stage/Comilla.app"
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
if ! mv "$stage/Comilla.app" "$app"; then
    if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$app"; fi
    exit 1
fi
echo "Built $app"
