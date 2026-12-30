#!/bin/bash
# Compile "VPN Rotate.app" à côté de ce dossier
set -e
cd "$(dirname "$0")/.."
APP="VPN Rotate.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Optimisé pour la taille : modules compilés ensemble, code inutilisé et symboles retirés
xcrun swiftc -parse-as-library -Osize -wmo -Xlinker -dead_strip -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  app/App.swift app/Model.swift app/Display.swift app/Theme.swift app/Header.swift app/MapPin.swift app/Dashboard.swift app/Traffic.swift app/Servers.swift app/ServerRow.swift app/ServersParts.swift app/ServersPanels.swift app/Settings.swift app/SettingsEssentials.swift app/SettingsAdvanced.swift app/SettingsStyle.swift app/SettingsRotation.swift app/SettingsApp.swift app/LogPage.swift app/Types.swift app/ModelLibrary.swift app/ModelBackup.swift app/ModelLatency.swift app/ModelActions.swift app/ModelLive.swift app/ModelAlerts.swift app/ModelTraffic.swift app/ModelAddress.swift app/History.swift app/Stats.swift app/Circuit.swift app/WorldMap.swift app/Notifier.swift app/MenuBar.swift app/Glass.swift app/Updater.swift app/Uplink.swift app/LoginItem.swift app/Latency.swift app/Groups.swift app/Filters.swift app/Kinds.swift app/Health.swift app/Hotkey.swift app/Panel.swift app/Automation.swift app/AutomationSettings.swift app/Speed.swift app/Smart.swift app/Quiet.swift app/Weekly.swift app/Apps.swift app/SpeedChart.swift app/Score.swift app/DataCap.swift app/Profiles.swift app/Drop.swift app/Battery.swift app/IPLog.swift app/Monthly.swift app/Welcome.swift app/DNSTest.swift app/Records.swift app/StatsCards.swift app/Diagnostic.swift app/ServerLists.swift app/Safety.swift app/Journal.swift app/Reminder.swift app/SwitchChart.swift -o "$APP/Contents/MacOS/VPNRotation"
xcrun strip -rSTx "$APP/Contents/MacOS/VPNRotation" 2>/dev/null
cp app/AppIcon.icns app/countries.bin app/VPNRotate.sdef "$APP/Contents/Resources/"
# Textes de l'interface : français (langue du code) et anglais
cp -R app/fr.lproj app/en.lproj "$APP/Contents/Resources/"
cp app/install.sh app/control.sh app/rotate.sh app/net.sh app/stats.sh "$APP/Contents/Resources/"

# WireGuard est embarqué : rien à installer sur le Mac qui reçoit l'application
# Le Homebrew de l'architecture du Mac d'abord : l'ancien (/usr/local) peut passer en premier dans le PATH
case "$(uname -m)" in arm64) CANDIDATES="/opt/homebrew /usr/local" ;; *) CANDIDATES="/usr/local /opt/homebrew" ;; esac
BREW=""
for prefix in $CANDIDATES "$(brew --prefix 2>/dev/null)"; do
  [ -n "$prefix" ] && [ -x "$prefix/bin/wg" ] && [ -x "$prefix/bin/bash" ] && [ -x "$prefix/bin/wireguard-go" ] && { BREW="$prefix"; break; }
done
[ -n "$BREW" ] || BREW=/opt/homebrew
WG="$APP/Contents/Resources/wireguard"
mkdir -p "$WG/bin" "$WG/lib"
for tool in bash wg wg-quick wireguard-go; do
  [ -x "$BREW/bin/$tool" ] || { echo "Manquant : brew install wireguard-tools bash" >&2; exit 1; }
  cp -L "$BREW/bin/$tool" "$WG/bin/$tool"
  chmod 755 "$WG/bin/$tool"
done
# Les bibliothèques de bash sont copiées à côté de lui
for dep in $(otool -L "$WG/bin/bash" | awk -v b="$BREW/" 'index($1, b) == 1 { print $1 }'); do
  name="$(basename "$dep")"
  cp -L "$dep" "$WG/lib/$name"
  chmod 644 "$WG/lib/$name"
  install_name_tool -id "@executable_path/../lib/$name" "$WG/lib/$name" 2>/dev/null
  install_name_tool -change "$dep" "@executable_path/../lib/$name" "$WG/bin/bash" 2>/dev/null
done
for file in "$WG"/lib/* "$WG/bin/bash" "$WG/bin/wg" "$WG/bin/wireguard-go"; do
  if otool -L "$file" | tail -n +2 | grep -q "$BREW/"; then
    echo "Dépendance non embarquée : $file" >&2
    exit 1
  fi
  codesign --force --sign - "$file" 2>/dev/null
done
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>VPN Rotate</string>
  <key>CFBundleDisplayName</key><string>VPN Rotate</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>CFBundleLocalizations</key><array><string>fr</string><string>en</string></array>
  <key>CFBundleIdentifier</key><string>local.vpnrotate.app</string>
  <key>CFBundleExecutable</key><string>VPNRotation</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.44</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSAppleScriptEnabled</key><true/>
  <key>OSAScriptingDefinition</key><string>VPNRotate.sdef</string>
  <key>NSLocationUsageDescription</key><string>macOS ne donne le nom du réseau Wi-Fi qu'avec cet accès. VPN Rotate ne lit jamais votre position.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>macOS ne donne le nom du réseau Wi-Fi qu'avec cet accès. VPN Rotate ne lit jamais votre position.</string>
</dict>
</plist>
EOF
codesign --force --sign - "$APP"
echo "Créée : $PWD/$APP"
