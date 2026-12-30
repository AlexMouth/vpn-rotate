#!/bin/bash
# Cumule le temps et les données de chaque serveur, et surveille le tunnel.
# Lancé chaque minute par launchd, et inclus par rotate.sh et control.sh
# pour compter la fin d'une session avant de couper le tunnel.
# Nécessite les variables SHARE et RUN.
#   stats.tsv   : identifiant, nom, secondes, octets reçus, octets envoyés
#   history.tsv : heure (epoch), identifiant, secondes, octets reçus, octets envoyés
#                 Les jours anciens n'ont qu'une ligne par serveur, datée de midi
#                 et une seconde : seule une heure ronde est un détail par heure
#   stats.state : session en cours et dernier relevé

# Au-delà de cet écart entre deux relevés, le Mac dormait
STATS_MAX_GAP=150
# Jours relevés gardés heure par heure. Comptés en UTC et non d'après l'horloge,
# avec deux jours de marge : une date fausse n'efface pas tout le détail récent
HISTORY_DAYS=92

# Début commun des programmes awk : reconnaît une ligne entière et lisible
HISTORY_VALID='
  function valid() {
    return NF == 5 && length($1) == 10 && $1 ~ /^[0-9]+$/ && $2 != "" &&
      $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/
  }
'

record_stats() {
  local lock="$SHARE/stats.lock" i
  [ -f "$SHARE/status" ] || return 0
  # Un seul relevé à la fois
  for ((i = 0; i < 20; i++)); do
    if mkdir "$lock" 2>/dev/null; then
      record_sample
      rmdir "$lock" 2>/dev/null
      return 0
    fi
    sleep 0.1
  done
  # Verrou abandonné par un processus interrompu
  if [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
    rmdir "$lock" 2>/dev/null
  fi
  return 0
}

record_sample() {
  local id iface started now counters rx tx
  local session last last_rx last_tx seconds key name hour code=0

  IFS=$'\t' read -r id iface started < "$SHARE/status" || return 0
  [[ "$started" =~ ^[0-9]+$ ]] || return 0
  # Le tunnel doit encore exister (pas le cas après un redémarrage)
  [ -n "$iface" ] && [ "$(cat "$RUN/$id.name" 2>/dev/null)" = "$iface" ] || return 0

  counters=$(wg show "$iface" transfer 2>/dev/null) || return 0
  [ -n "$counters" ] || return 0
  read -r rx tx <<< "$(echo "$counters" |
    awk '{ r += $2; t += $3 } END { printf "%.0f %.0f", r, t }')"
  now=$(date +%s)

  session="$id-$started"
  last=$started last_rx=0 last_tx=0
  if [ -f "$SHARE/stats.state" ]; then
    local saved saved_time saved_rx saved_tx
    read -r saved saved_time saved_rx saved_tx < "$SHARE/stats.state"
    if [ "$saved" = "$session" ]; then
      last=$saved_time last_rx=$saved_rx last_tx=$saved_tx
    fi
  fi

  seconds=$((now - last))
  [ "$seconds" -ge 0 ] || seconds=0
  [ "$seconds" -le "$STATS_MAX_GAP" ] || seconds=60
  # Compteurs repartis de zéro : tout est nouveau
  [ "$rx" -ge "$last_rx" ] || last_rx=0
  [ "$tx" -ge "$last_tx" ] || last_tx=0

  key=$(awk -F '\t' -v id="$id" '$1 == id { print $2 }' "$SHARE/ids.tsv" 2>/dev/null)
  name=$(awk -F '\t' -v id="$id" '$1 == id { print $2 }' "$SHARE/names.tsv" 2>/dev/null)
  [ -n "$key" ] || return 0

  [ -f "$SHARE/stats-since" ] || echo "$started" > "$SHARE/stats-since"
  touch "$SHARE/stats.tsv"
  # ENVIRON évite qu'awk interprète les caractères spéciaux d'un nom
  KEY="$key" NAME="${name:-$id}" awk -F '\t' -v OFS='\t' \
    -v s="$seconds" -v r="$((rx - last_rx))" -v t="$((tx - last_tx))" '
    $1 == ENVIRON["KEY"] {
      $2 = ENVIRON["NAME"]
      $3 = sprintf("%.0f", $3 + s)
      $4 = sprintf("%.0f", $4 + r)
      $5 = sprintf("%.0f", $5 + t)
      found = 1
    }
    { print }
    END { if (!found) print ENVIRON["KEY"], ENVIRON["NAME"], s, r, t }
  ' "$SHARE/stats.tsv" > "$SHARE/stats.new" || return 0
  # Même relevé, rangé dans l'heure en cours pour les graphiques
  hour=$((now - now % 3600))
  touch "$SHARE/history.tsv"
  # Code 3 : écriture réussie, mais il y a trop de jours heure par heure
  KEY="$key" awk -F '\t' -v OFS='\t' -v h="$hour" -v max="$HISTORY_DAYS" \
    -v s="$seconds" -v r="$((rx - last_rx))" -v t="$((tx - last_tx))" "$HISTORY_VALID"'
    $1 == h && $2 == ENVIRON["KEY"] {
      $3 = sprintf("%.0f", $3 + s)
      $4 = sprintf("%.0f", $4 + r)
      $5 = sprintf("%.0f", $5 + t)
      found = 1
    }
    { print }
    valid() && $1 % 3600 == 0 && !(int($1 / 86400) in days) { days[int($1 / 86400)]; count++ }
    END {
      if (!found && s + r + t > 0) print h, ENVIRON["KEY"], s, r, t
      if (count > max) exit 3
    }
  ' "$SHARE/history.tsv" > "$SHARE/history.new" || code=$?
  [ "$code" = 0 ] || [ "$code" = 3 ] || return 0
  mv "$SHARE/stats.new" "$SHARE/stats.tsv"
  mv "$SHARE/history.new" "$SHARE/history.tsv"
  echo "$session $now $rx $tx" > "$SHARE/stats.state"
  chmod 644 "$SHARE/stats.tsv" "$SHARE/history.tsv" "$SHARE/stats-since"
  [ "$code" = 0 ] || compact_history || true
}

# Réunit en une ligne par serveur les heures du jour le plus ancien. Un seul jour
# par relevé, sous le même verrou. Au moindre doute, l'historique reste intact.
compact_history() {
  local file="$SHARE/history.tsv" new="$SHARE/history.day" oldest start end noon
  oldest=$(awk -F '\t' "$HISTORY_VALID"'
    valid() && $1 % 3600 == 0 && (min == "" || $1 < min) { min = $1 }
    END { print min }
  ' "$file") || return 1
  [[ "$oldest" =~ ^[0-9]{10}$ ]] || return 1
  # Jour du Mac : il peut durer 23 ou 25 h, ou ne pas commencer à minuit
  start=$(date -r "$oldest" -v0H -v0M -v0S +%s) || return 1
  end=$(date -r "$oldest" -v12H -v+1d -v0H -v0M -v0S +%s) || return 1
  noon=$(date -r "$oldest" -v12H -v0M -v1S +%s) || return 1
  [ "$start" -le "$oldest" ] && [ "$oldest" -lt "$end" ] &&
    [ "$start" -le "$noon" ] && [ "$noon" -lt "$end" ] &&
    [ $((noon % 3600)) -ne 0 ] || return 1

  awk -F '\t' -v OFS='\t' -v start="$start" -v end="$end" -v noon="$noon" "$HISTORY_VALID"'
    valid() && ($1 == noon || ($1 % 3600 == 0 && $1 >= start && $1 < end)) {
      if (!($2 in seconds)) keys[++count] = $2
      seconds[$2] += $3; received[$2] += $4; sent[$2] += $5
      next
    }
    { print }
    END {
      for (i = 1; i <= count; i++)
        printf "%s\t%s\t%.0f\t%.0f\t%.0f\n", noon, keys[i],
          seconds[keys[i]], received[keys[i]], sent[keys[i]]
    }
  ' "$file" > "$new" || { rm -f "$new"; return 1; }
  # Fichier incomplet (disque plein) ou erreur de calcul : rien n'est remplacé
  if [ "$(history_totals "$new")" = "$(history_totals "$file")" ] &&
    chmod 644 "$new" && mv "$new" "$file"; then
    return 0
  fi
  rm -f "$new"
  return 1
}

# Totaux des lignes lisibles, et nombre d'autres lignes
history_totals() {
  awk -F '\t' "$HISTORY_VALID"'
    valid() { s += $3; r += $4; t += $5; next }
    { other++ }
    END { printf "%.0f %.0f %.0f %d", s, r, t, other }
  ' "$1"
}

# Durée (s) avant de tout réessayer quand le tunnel en attente reste muet
WAIT_RETRY=600

# Demande à rotate.sh de quitter la session tun_id-tun_since, devenue muette
request_change() {
  echo "$(date '+%F %T') $1"
  echo "$tun_id-$tun_since $(date +%s)" > "$DIR/request"
  # Sans -k : un changement déjà en cours n'est pas interrompu
  if ! launchctl kickstart system/local.vpnrotate >/dev/null 2>&1; then
    rm -f "$DIR/request"
    echo "$(date '+%F %T') la reconnexion n'a pas pu être lancée"
  fi
}

# Vrai si la session vue au début est toujours celle du fichier donné
same_session() {
  local seen="$tun_id-$tun_iface-$tun_since"
  read_tunnel "$1" && [ "$tun_id-$tun_iface-$tun_since" = "$seen" ]
}

# Le serveur en attente répond de nouveau : il devient la session en cours.
# Le pare-feu et le blocage de l'IPv6 sont déjà en place depuis sa connexion.
end_waiting() {
  same_session "$SHARE/waiting" || return 0
  printf '%s\t%s\t%s\n' "$tun_id" "$tun_iface" "$(date +%s)" > "$SHARE/status.new"
  chmod 644 "$SHARE/status.new"
  # Échoue si rotate.sh vient de couper ce tunnel
  if mv "$SHARE/waiting" "$SHARE/waiting.old" 2>/dev/null; then
    mv -f "$SHARE/status.new" "$SHARE/status"
    rm -f "$SHARE/waiting.old" "$DIR/alerted"
    echo "$(date '+%F %T') connecté : $(server_label "$tun_id")"
  else
    rm -f "$SHARE/status.new"
  fi
}

# Coupures passagères tolérées : au-delà de DROP_MAX en DROP_WINDOW secondes, on change
DROP_MAX=3
DROP_WINDOW=900

# Note une coupure passagère du tunnel (clé de session). Vrai si elles sont trop nombreuses.
unstable() {
  local now kept
  now=$(date +%s)
  kept=$(awk -v key="$1" -v since="$((now - DROP_WINDOW))" '$1 == key && $2 >= since' "$DIR/drops" 2>/dev/null)
  { [ -z "$kept" ] || printf '%s\n' "$kept"; printf '%s %s\n' "$1" "$now"; } > "$DIR/drops"
  [ "$(wc -l < "$DIR/drops")" -ge "$DROP_MAX" ]
}

# Vérifie chaque minute que le blocage hors VPN est toujours en place : une autre
# app ou macOS peut vider les règles du pare-feu. S'il a disparu, il est remis.
watch_killswitch() {
  local iface=""
  killswitch_enabled || return 0
  # Changement de serveur en cours : rotate.sh s'en occupe
  if pgrep -f "$H/rotate.sh" >/dev/null 2>&1; then return 0; fi
  if read_tunnel "$SHARE/status" || read_tunnel "$SHARE/waiting"; then iface=$tun_iface; fi
  if killswitch_works "$iface"; then note_killswitch ok; return 0; fi
  # Adresses gardées d'abord : les DNS peuvent ne pas répondre
  if SAVED_FIRST=1 killswitch_on "$iface"; then
    echo "$(date '+%F %T') blocage hors VPN disparu, remis en place"
  fi
}

# Vérifie chaque minute le tunnel en cours
watch_tunnel() {
  local age
  if read_tunnel "$SHARE/status"; then
    # Un changement de réseau peut effacer le blocage de l'IPv6 : on le repose
    block_ipv6
    follow_network "$tun_iface" "$tun_id"
    has_network || return 0
    if ! server_alive "$tun_iface"; then
      # Réseau coupé ou serveur changé pendant la vérification : rien à faire
      has_network && same_session "$SHARE/status" || return 0
      request_change "sans réponse : $(server_label "$tun_id"), reconnexion demandée"
      return 0
    fi
    # Le serveur répond au VPN mais peut ne plus rien laisser passer vers Internet.
    # Deux minutes de suite, pour ne pas réagir à un simple raté (réveil, changement de réseau).
    if passes_traffic "$tun_iface"; then rm -f "$DIR/no-traffic"; return 0; fi
    local key="$tun_id-$tun_since" seen="" count=0
    { read -r seen count < "$DIR/no-traffic"; } 2>/dev/null || true
    [ "$seen" = "$key" ] && [[ "$count" =~ ^[0-9]+$ ]] || count=0
    count=$((count + 1))
    if [ "$count" -lt 2 ]; then
      echo "$key $count" > "$DIR/no-traffic"
      # Pas deux minutes de suite, mais des coupures qui reviennent : connexion instable
      if unstable "$key"; then
        rm -f "$DIR/no-traffic" "$DIR/drops"
        has_network && same_session "$SHARE/status" || return 0
        request_change "connexion instable : $(server_label "$tun_id"), $DROP_MAX coupures en $((DROP_WINDOW / 60)) min, changement demandé"
      fi
      return 0
    fi
    rm -f "$DIR/drops"
    rm -f "$DIR/no-traffic"
    has_network && same_session "$SHARE/status" || return 0
    request_change "sans réponse : $(server_label "$tun_id"), Internet ne passe plus, reconnexion demandée"
  elif [ ! -f "$SHARE/status" ] && read_tunnel "$SHARE/waiting"; then
    block_ipv6
    follow_network "$tun_iface" "$tun_id"
    has_network || return 0
    if probe "$tun_iface"; then
      end_waiting
      return 0
    fi
    has_network && same_session "$SHARE/waiting" || return 0
    age=$(($(date +%s) - tun_since))
    if [ "$age" -ge "$WAIT_RETRY" ]; then
      request_change "toujours sans réponse : $(server_label "$tun_id"), nouvel essai"
    fi
  fi
}

# Exécuté directement (et non inclus) : un relevé
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  umask 022
  ROOT=""
  if [ "$(id -u)" -ne 0 ]; then
    ROOT="${VPNROTATE_TEST_ROOT:?Droits administrateur requis}"
  else
    # Uniquement des programmes que seul un administrateur peut modifier
    export PATH="/Library/PrivilegedHelperTools/local.vpnrotate/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    export LC_ALL=C HOME=/var/root
    unset LANGUAGE
  fi
  H="$ROOT/Library/PrivilegedHelperTools/local.vpnrotate"
  DIR="$H/etc"
  SHARE="$H/share"
  RUN="$ROOT/var/run/wireguard"
  PLIST="$ROOT/Library/LaunchDaemons/local.vpnrotate.plist"
  . "$H/net.sh"
  # Pause : rien à relever. À la fin, la reprise est retentée chaque minute
  # jusqu'à ce que rotate.sh supprime le fichier.
  if [ -e "$SHARE/paused" ]; then
    if ! pause_active && ! start_resume; then
      echo "$(date '+%F %T') la reprise du VPN n'a pas pu être lancée, nouvel essai dans une minute"
    fi
    exit 0
  fi
  record_stats
  watch_killswitch
  watch_tunnel
  # Changement reporté puis report fini sans que l'application le lève (app quittée) :
  # le changement a lieu maintenant
  if [ -e "$SHARE/held" ] && ! hold_active; then
    rm -f "$SHARE/held" "$SHARE/hold"
    echo "$(date '+%F %T') fin du report, changement de serveur"
    restart_rotation || echo "$(date '+%F %T') le changement reporté n'a pas pu être lancé"
  fi
fi
