#!/bin/bash
# Dessine chaque écran de l'application, en français et en anglais, puis vérifie les images.
# Usage : tests/screens.sh [DOSSIER_DES_IMAGES]. Données inventées ; ni VPN, ni réseau, ni vos réglages.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TMPDIR:-/tmp}/vpnrotate-tests/ecrans-travail"
mkdir -p "$WORK"
OUT="${1:-${TMPDIR:-/tmp}/vpnrotate-tests/ecrans}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
grep -v '^@main' "$ROOT/app/App.swift" > "$WORK/App.swift"
FILES=("$WORK/App.swift")
for file in $(grep 'app/App.swift' "$ROOT/app/build.sh" | tr ' ' '\n' | grep '\.swift$'); do
  [ "$file" = app/App.swift ] || FILES+=("$ROOT/$file")
done
xcrun swiftc -parse-as-library -Onone -suppress-warnings -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  "${FILES[@]}" "$ROOT/tests/Screens.swift" -o "$WORK/Screens"

# Une fausse application par langue, avec son propre identifiant : vos réglages ne sont ni lus ni changés
draw() {
  local lang="$1" app="$WORK/$1.app/Contents"
  mkdir -p "$app/MacOS" "$app/Resources/wireguard/bin" "$OUT/$lang" "$WORK/$lang-data"
  cp "$WORK/Screens" "$app/MacOS/Screens"
  cp "$ROOT/app/countries.bin" "$ROOT/app/AppIcon.icns" "$app/Resources/"
  cp -R "$ROOT/app/$lang.lproj" "$app/Resources/"
  # Les textes qui finissent exprès par « … », pour les distinguer des textes coupés
  cat "$ROOT"/app/*.swift "$ROOT/app/en.lproj/Localizable.strings" | grep '…' > "$app/Resources/textes.txt"
  cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>VPN Rotate</string>
  <key>CFBundleIdentifier</key><string>local.vpnrotate.screens.$lang</string>
  <key>CFBundleExecutable</key><string>Screens</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleDevelopmentRegion</key><string>$lang</string>
  <key>CFBundleLocalizations</key><array><string>$lang</string></array>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
  VPNROTATE_TEST_ROOT="$WORK/$lang-data" VPNROTATE_LIBRARY="$WORK/$lang-data/library" \
    "$app/MacOS/Screens" "$OUT/$lang" -AppleLanguages "($lang)" -AppleLocale "$2" 2>"$WORK/$lang.err" \
    || { tail -5 "$WORK/$lang.err"; return 1; }
}
draw fr fr_FR > "$WORK/fr.txt" & A=$!
draw en en_US > "$WORK/en.txt" & B=$!
status=0
wait $A || status=1
wait $B || status=1
echo "Français"; cat "$WORK/fr.txt"
echo "Anglais"; cat "$WORK/en.txt"
echo "Images : $OUT"
exit $status
