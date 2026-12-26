#!/bin/bash
# Tous les tests, en même temps. Rien n'est changé sur le Mac : ni VPN, ni réseau, ni réglages.
cd "$(dirname "$0")" || exit 1
OUT="${TMPDIR:-/tmp}/vpnrotate-tests"
mkdir -p "$OUT"
./scripts.sh > "$OUT/scripts.txt" 2>&1 & A=$!
./app.sh "$@" > "$OUT/app.txt" 2>&1 & B=$!
python3 -I translations.py > "$OUT/translations.txt" 2>&1 & C=$!
./screens.sh > "$OUT/screens.txt" 2>&1 & D=$!
status=0
wait $A || status=1
wait $B || status=1
wait $C || status=1
wait $D || status=1
for name in scripts app translations screens; do echo "== $name"; cat "$OUT/$name.txt"; done
if [ $status = 0 ]; then echo "Tous les tests passent."; else echo "DES TESTS ÉCHOUENT."; fi
exit $status
