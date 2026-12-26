#!/bin/bash
# Prépare une publication à partir du dernier commit : tests, application, archive et signature.
# Usage : tools/prepare.sh DOSSIER_VIDE — y laisse VPN-Rotate.zip et VPN-Rotate.zip.sig. Ne publie rien.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ -n "$1" ] || { echo "Usage : tools/prepare.sh DOSSIER_VIDE" >&2; exit 1; }
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
[ -z "$(ls -A "$OUT")" ] || { echo "Ce dossier n'est pas vide : $OUT" >&2; exit 1; }
[ -z "$(git -C "$ROOT" status --porcelain)" ] || { echo "Des changements ne sont pas enregistrés dans git." >&2; exit 1; }

mkdir "$OUT/source"
git -C "$ROOT" archive HEAD | tar -x -C "$OUT/source"
# Tests et compilation en même temps
"$OUT/source/tests/all.sh" > "$OUT/tests.txt" 2>&1 & TESTS=$!
"$OUT/source/app/build.sh"
wait $TESTS || { grep -v '  ok  ' "$OUT/tests.txt" >&2; exit 1; }
tail -1 "$OUT/tests.txt"

APP="$OUT/source/VPN Rotate.app"
codesign --verify --deep --strict "$APP"
ditto -c -k --keepParent "$APP" "$OUT/VPN-Rotate.zip"
xcrun swift "$ROOT/tools/sign.swift" sign "$OUT/VPN-Rotate.zip"
# L'application doit accepter cette signature, sinon personne ne pourrait se mettre à jour
"$OUT/source/tests/app.sh" "$OUT/VPN-Rotate.zip" "$OUT/VPN-Rotate.zip.sig" | tail -1 | grep '  ok  '
echo "Prête : version $(defaults read "$APP/Contents/Info" CFBundleShortVersionString) dans $OUT"
