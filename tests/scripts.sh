#!/bin/bash
# Teste rotate.sh et control.sh dans un faux dossier racine, avec de fausses
# commandes réseau (tests/fake). Rien n'est changé sur le Mac.
[ "$(id -u)" -ne 0 ] || { echo "À lancer sans droits administrateur." >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
app="$here/../app"
work=$(mktemp -d "${TMPDIR:-/tmp}/vpnrotate-tests.XXXXXX")
trap 'rm -r "$work"' EXIT
export PATH="$here/fake:/usr/bin:/bin:/usr/sbin:/sbin"
# Une vraie commande appelée par erreur changerait les réglages du Mac
for c in networksetup wg-quick wg route pfctl launchctl pkill pgrep; do
  [ "$(command -v "$c")" = "$here/fake/$c" ] || { echo "Fausse commande absente : $c" >&2; exit 1; }
done
failed=0

ok() { # ok "ce qui est attendu" commande...
  local what="$1"; shift
  if "$@"; then echo "  ok     $what"; else echo "  ÉCHEC  $what"; failed=1; fi
}
same() { if [ "$1" != "$2" ]; then echo "         obtenu : $1 / attendu : $2"; return 1; fi; }
logged() { grep -q -- "$1" "$LOG"; }
absent() { ! grep -q -- "$1" "$2" 2>/dev/null; }
dns() { tr '\n' ' ' < "$FAKE/net/$1.dnsservers" | sed 's/ $//'; }
original() { same "$(dns Wi-Fi)" "" && same "$(dns 'USB LAN')" "9.9.9.9 1.1.1.1" && same "$(cat "$FAKE/net/USB LAN.searchdomains")" "maison.lan"; }
tunnel() { same "$(dns Wi-Fi)" "$1" && same "$(dns 'USB LAN')" "$1"; }
rotate() { "$H/rotate.sh" >> "$LOG" 2>&1; }
# Le relevé de chaque minute
watch() { "$H/stats.sh" >> "$LOG" 2>&1; }
state() { grep -q "^$1 [0-9]*$" "$H/share/killswitch"; }

# Trois serveurs ; $1 : DNS du deuxième (vide = aucun)
setup() {
  echo "$1"
  export VPNROTATE_TEST_ROOT="$work/$((++n))" FAKE="$work/fake$n"
  export RUN_FAKE="$VPNROTATE_TEST_ROOT/var/run/wireguard"
  H="$VPNROTATE_TEST_ROOT/Library/PrivilegedHelperTools/local.vpnrotate"
  LOG="$VPNROTATE_TEST_ROOT/var/log/vpnrotate.log"
  mkdir -p "$FAKE/net" "$RUN_FAKE" "$H/etc" "$H/share" "$(dirname "$LOG")"
  : > "$LOG"; : > "$FAKE/writes"
  cp "$app"/{net,rotate,stats,control}.sh "$H/"
  chmod +x "$H"/*.sh
  : > "$FAKE/net/Wi-Fi.dnsservers"
  printf '9.9.9.9\n1.1.1.1\n' > "$FAKE/net/USB LAN.dnsservers"
  printf 'maison.lan\n' > "$FAKE/net/USB LAN.searchdomains"
  conf vpn01 10.2.0.1; conf vpn02 "${2-10.2.0.1}"; conf vpn03 10.2.0.1
  echo sequential > "$H/etc/order"; echo on > "$H/etc/killswitch"
}
conf() {
  { echo "[Interface]"; echo "PrivateKey = AAAA="; echo "Address = 10.2.0.2/32"
    if [ -n "$2" ]; then echo "DNS = $2"; fi
    echo "[Peer]"; echo "PublicKey = BBBB="; echo "AllowedIPs = 0.0.0.0/0"; echo "Endpoint = 192.0.2.${1#vpn0}:51820"
  } > "$H/etc/$1.conf"
}

setup "Connexion puis changement de serveur"
rotate
ok "connecté au premier serveur" logged "connecté : vpn01"
ok "DNS du VPN posé partout" tunnel 10.2.0.1
: > "$FAKE/writes"; : > "$FAKE/seen"
rotate
ok "connecté au deuxième" logged "connecté : vpn02"
ok "aucun DNS réécrit pendant le changement" same "$(wc -l < "$FAKE/writes" | tr -d ' ')" 0
ok "wg-quick voit les réglages d'origine, pas ceux du VPN" absent 10.2.0.1 "$FAKE/seen"
ok "durée du changement notée" logged "changement de serveur en "
ok "journal sans détails techniques" absent '^\[#\]\|routing socket' "$LOG"
"$H/control.sh" stop
ok "arrêt : DNS d'origine remis" original

setup "Serveur avec un autre DNS" 10.9.0.1
rotate; rotate
ok "DNS du nouveau serveur posé" tunnel 10.9.0.1
"$H/control.sh" stop
ok "arrêt : DNS d'origine remis" original

setup "Serveur sans DNS" ""
rotate; rotate
ok "connecté" logged "connecté : vpn02"
ok "DNS d'origine remis" original

setup "Serveur suivant en panne"
rotate; touch "$FAKE/broken-vpn02"; rotate
ok "panne notée avec son détail" logged "wg-quick: panne de vpn02"
ok "connecté au suivant" logged "connecté : vpn03"
ok "DNS du VPN en place" tunnel 10.2.0.1

setup "Serveur suivant muet"
rotate; touch "$FAKE/mute-vpn02"; rotate
ok "connecté au suivant" logged "connecté : vpn03"
"$H/control.sh" stop
ok "arrêt : DNS d'origine remis" original

setup "Tous les serveurs en panne"
rotate; touch "$FAKE"/broken-vpn0{1,2,3}; rotate
ok "échec signalé" logged "ÉCHEC : aucun serveur joignable"
ok "DNS d'origine remis" original

setup "Changement interrompu, puis relancé"
rotate; rm "$RUN_FAKE/vpn01.name"; rotate
ok "connecté" logged "connecté : vpn02"
"$H/control.sh" stop
ok "arrêt : DNS d'origine remis" original

setup "Blocage hors VPN"
rotate; : > "$FAKE/pf"; rotate
ok "jamais retiré pendant le changement" absent '-F all\|-X' "$FAKE/pf"
ok "état réel noté pour l'app" state ok
ok "règles du tunnel en place" grep -q '^pass out quick on utun9 ' "$FAKE/pf-rules"

setup "Blocage hors VPN contrôlé chaque minute"
rotate; : > "$FAKE/pf"; watch
ok "en place : rien n'est réécrit" absent '-f -' "$FAKE/pf"
ok "état noté" state ok
rm "$FAKE/pf-rules"; watch
ok "règles vidées : remises" grep -q '^block return out quick all' "$FAKE/pf-rules"
ok "tunnel toujours autorisé" grep -q '^pass out quick on utun9 ' "$FAKE/pf-rules"
ok "noté dans le journal" logged "blocage hors VPN disparu, remis en place"
ok "état noté" state ok
rm "$FAKE/pf-enabled"; watch
ok "pare-feu coupé : rallumé" test -e "$FAKE/pf-enabled"
rm "$FAKE/pf-rules"; touch "$FAKE/pf-refuse"; watch; watch
ok "remise impossible : état noté" state ko
ok "échec écrit une seule fois" same "$(grep -c 'ÉCHEC : blocage hors VPN' "$LOG")" 1
rm "$FAKE/pf-refuse"; watch
ok "de nouveau possible : remis" state ok
touch "$FAKE/pf-foreign"; watch; watch
ok "règles principales remplacées : état noté" state ko
ok "échec écrit une seule fois" same "$(grep -c "ÉCHEC : le pare-feu du Mac" "$LOG")" 1
"$H/control.sh" stop
ok "arrêt : état effacé" test ! -e "$H/share/killswitch"
ok "arrêt : règles retirées" test ! -e "$FAKE/pf-rules"

setup "Blocage désactivé"
echo off > "$H/etc/killswitch"; rotate; watch
ok "aucune règle posée" test ! -e "$FAKE/pf-rules"
ok "aucun état noté" test ! -e "$H/share/killswitch"

exit "$failed"
