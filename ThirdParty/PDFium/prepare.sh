#!/bin/zsh
set -eu
root="${0:A:h}"
mkdir -p "$1/Frameworks" "$1/Resources/PDFium"
lib="$1/Frameworks/libpdfium.dylib"
gzip -dc "$root/libpdfium.dylib.gz" >"$lib"
[[ $(shasum -a 256 "$lib"|cut -d' ' -f1) == dcd603741402aab9cb2b71ee7d1857adf3b45b2d88a1c1bd53df8d654ce3a92d ]]
install_name_tool -id @rpath/libpdfium.dylib "$lib"
codesign --force --sign - "$lib"
cp -R "$root/licenses" "$root/version.json" "$root/README.md" "$1/Resources/PDFium/"
