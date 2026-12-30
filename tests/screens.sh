#!/bin/bash
# Dessine chaque écran de l'application, en français et en anglais, puis vérifie les images.
# Usage : tests/screens.sh [DOSSIER_DES_IMAGES] [DÉBUTS_DE_NOMS], par exemple « carte,arret » pour
# ne redessiner que ces écrans. Données inventées ; ni VPN, ni réseau, ni vos réglages.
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
xcrun swiftc -j "$(sysctl -n hw.ncpu)" -parse-as-library -Onone -suppress-warnings -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  "${FILES[@]}" "$ROOT/tests/Screens.swift" -o "$WORK/Screens"

# Une fausse application par langue, avec son propre identifiant : vos réglages ne sont ni lus ni changés
draw() {
  local lang="$1" part="$3" name="$1-$3"
  local app="$WORK/$name.app/Contents"
  mkdir -p "$app/MacOS" "$app/Resources/wireguard/bin" "$OUT/$lang" "$WORK/$name-data"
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
  <key>CFBundleIdentifier</key><string>local.vpnrotate.screens.$name</string>
  <key>CFBundleExecutable</key><string>Screens</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleDevelopmentRegion</key><string>$lang</string>
  <key>CFBundleLocalizations</key><array><string>$lang</string></array>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
  VPNROTATE_TEST_ROOT="$WORK/$name-data" VPNROTATE_LIBRARY="$WORK/$name-data/library" \
    "$app/MacOS/Screens" "$OUT/$lang" "$part/$PARTS" "$ONLY" -AppleLanguages "($lang)" -AppleLocale "$2" 2>"$WORK/$name.err" \
    || { tail -5 "$WORK/$name.err"; return 1; }
}
# Chaque langue est partagée entre deux dessinateurs, qui travaillent en même temps
PARTS=2 ONLY="${2:-}" status=0 jobs=()
for part in 1 2; do
  draw fr fr_FR $part > "$WORK/fr-$part.txt" & jobs+=($!)
  draw en en_US $part > "$WORK/en-$part.txt" & jobs+=($!)
done
for job in "${jobs[@]}"; do wait "$job" || status=1; done
echo "Français"; cat "$WORK"/fr-[12].txt
echo "Anglais"; cat "$WORK"/en-[12].txt
echo "Images : $OUT"
exit $status
