#!/bin/bash
# Coupe le tunnel actif et monte le serveur suivant (lancé par launchd en root).
# Serveur unique : lancé chaque minute, ne reconnecte que si le tunnel est tombé.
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
LOG="$ROOT/var/log/vpnrotate.log"
RUN="$ROOT/var/run/wireguard"

. "$H/net.sh"
. "$H/stats.sh"

say() { echo "$(date '+%F %T') $1"; }

# Garde le journal sous 500 Ko (réécriture sur place)
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 512000 ]; then
  keep=$(tail -n 500 "$LOG")
  echo "$keep" > "$LOG"
fi

# Pause en cours : on ne touche à rien. Sinon, la reprise commence ici.
if [ -e "$SHARE/paused" ]; then
  if pause_active; then exit 0; fi
  rm -f "$SHARE/paused"
  say "fin de la pause, reprise du VPN"
fi

shopt -s nullglob
configs=("$DIR"/*.conf)
count=${#configs[@]}
if [ "$count" -eq 0 ]; then
  say "ÉCHEC : aucun serveur configuré" >&2
  exit 1
fi

last=$(cat "$DIR/index" 2>/dev/null || echo -1)
order=$(cat "$DIR/order" 2>/dev/null || echo sequential)

# Copies temporaires laissées par un lancement interrompu
rm -f "$DIR"/run/*.conf "$DIR/route-tried"

# Session en cours : connectée (status) ou montée mais sans réponse (waiting)
session="" old_id="" silent="" requested=""
if read_tunnel "$SHARE/status"; then
  session="$tun_id-$tun_since" old_id=$tun_id
elif read_tunnel "$SHARE/waiting"; then
  session="$tun_id-$tun_since" old_id=$tun_id silent=1
fi

# Changement demandé par stats.sh parce que le serveur ne répond plus
if [ -f "$DIR/request" ]; then
  target="" asked=""
  { read -r target asked < "$DIR/request"; } 2>/dev/null || true
  rm -f "$DIR/request"
  if [ -n "$session" ] && [[ "$asked" =~ ^[0-9]+$ ]]; then
    age=$(($(date +%s) - asked))
    if [ "$age" -ge 0 ] && [ "$age" -le 60 ]; then
      if [ "$target" = "$session" ]; then
        requested=1 silent=1
      elif [ ! -f "$DIR/next" ]; then
        # Un changement a déjà eu lieu entre-temps
        exit 0
      fi
    fi
  fi
fi

# Serveur unique : on n'y touche pas, sauf s'il ne répond plus ou si la
# reconnexion est demandée depuis l'application
if [ "$order" = fixed ] && [ ! -f "$DIR/next" ] && [ -z "$requested" ] && [ -n "$session" ]; then
  exit 0
fi

# Appel ou gros téléchargement en cours, signalé par l'application : le changement
# prévu attend. Un serveur muet ou un changement demandé passe avant.
if [ -n "$session" ] && [ -z "$silent" ] && [ ! -f "$DIR/next" ] && hold_active; then
  [ -e "$SHARE/held" ] || say "changement reporté : appel ou téléchargement en cours"
  date +%s > "$SHARE/held"
  chmod 644 "$SHARE/held"
  exit 0
fi
rm -f "$SHARE/hold" "$SHARE/held"

# Liste des serveurs à essayer, dans l'ordre
queue=()
if [ "$order" = random ]; then
  for ((i = 0; i < count; i++)); do
    [ "$i" -ne "$last" ] && queue+=("$i")
  done
  # Mélange de Fisher-Yates
  for ((i = ${#queue[@]} - 1; i > 0; i--)); do
    j=$((RANDOM % (i + 1)))
    tmp=${queue[$i]}; queue[$i]=${queue[$j]}; queue[$j]=$tmp
  done
  [ "$last" -ge 0 ] && [ "$last" -lt "$count" ] && queue+=("$last")
else
  for ((i = 1; i <= count; i++)); do
    queue+=($(((last + i) % count)))
  done
fi

# Serveurs souvent en panne, mis de côté 24 h : essayés en dernier
if [ "$order" != fixed ] && [ -f "$SHARE/benched" ]; then
  benched=$(awk -v now="$(date +%s)" '$2 > now { print $1 }' "$SHARE/benched")
  if [ -n "$benched" ]; then
    kept=() later=()
    for i in "${queue[@]}"; do
      if grep -qxF -- "$(basename "${configs[$i]}" .conf)" <<< "$benched"; then
        later+=("$i")
      else
        kept+=("$i")
      fi
    done
    queue=("${kept[@]}" "${later[@]}")
  fi
fi

# Serveur demandé explicitement depuis l'application : essayé en premier
if [ -f "$DIR/next" ]; then
  wanted=$(cat "$DIR/next")
  rm -f "$DIR/next"
  for ((i = 0; i < count; i++)); do
    [ "$(basename "${configs[$i]}" .conf)" = "$wanted" ] || continue
    rest=()
    for j in "${queue[@]}"; do
      [ "$j" -ne "$i" ] && rest+=("$j")
    done
    queue=("$i" "${rest[@]}")
  done
fi

# Une adresse gardée pour ce nom, entre crochets en IPv6. Au hasard s'il y en a
# plusieurs : si l'une ne répond plus, une autre sera essayée la fois suivante.
pick_ip() {
  local list v4 v6 chosen
  list=$(saved_ips "$1")
  v4=$(echo "$list" | grep -E '^[0-9.]+$')
  v6=$(echo "$list" | grep :)
  chosen=$v4
  if [ -z "$v4" ]; then
    chosen=$v6
  elif [ -n "$v6" ] && [ -z "$(gateway inet)" ] && [ -n "$(gateway inet6)" ]; then
    chosen=$v6
  fi
  [ -n "$chosen" ] || return 0
  chosen=$(echo "$chosen" | sed -n "$((RANDOM % $(echo "$chosen" | wc -l) + 1))p")
  case "$chosen" in
    *:*) echo "[$chosen]" ;;
    *) echo "$chosen" ;;
  esac
}

# Vérifie qu'un serveur répond, sans toucher au tunnel actuel : une interface
# de test, sans adresse ni route, lui demande une négociation à travers le
# tunnel actuel, puis disparaît. Vrai si le serveur a répondu en 3 secondes.
check_server() {
  local conf="$1" copy="$DIR/run/rotcheck.conf" namefile="$RUN/rotcheck.name"
  local line ip text="" iface="" i ok=1
  local pattern='^[[:space:]]*[Ee][Nn][Dd][Pp][Oo][Ii][Nn][Tt][[:space:]]*=[[:space:]]*([A-Za-z0-9.-]+):([0-9]+)[[:space:]]*$'
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ $pattern ]]; then
      ip=$(pick_ip "${BASH_REMATCH[1]}")
      [ -n "$ip" ] && line="Endpoint = $ip:${BASH_REMATCH[2]}"
    fi
    text="$text$line"$'\n'
  done < "$conf"
  (
    umask 077
    mkdir -p "$DIR/run"
    printf '%s' "$text" > "$copy"
  )
  mkdir -p "$RUN"
  rm -f "$namefile"
  if WG_TUN_NAME_FILE="$namefile" wireguard-go utun >/dev/null 2>&1 </dev/null; then
    iface=$(cat "$namefile" 2>/dev/null)
  fi
  if [[ "$iface" =~ ^utun[0-9]+$ ]] &&
     wg-quick strip "$copy" 2>/dev/null | wg setconf "$iface" /dev/stdin >/dev/null 2>&1; then
    poke "$iface"
    for ((i = 0; i < 15; i++)); do
      if [ "$(last_handshake "$iface")" -gt 0 ]; then ok=0; break; fi
      sleep 0.2
    done
  fi
  rm -f "$copy" "$namefile"
  if [[ "$iface" =~ ^utun[0-9]+$ ]]; then
    # Sans son fichier de contrôle, wireguard-go supprime l'interface
    rm -f "$RUN/$iface.sock"
    for ((i = 0; i < 10; i++)); do
      ifconfig "$iface" >/dev/null 2>&1 || break
      sleep 0.1
    done
  fi
  return "$ok"
}

# Avant de couper : les prochains serveurs (3 au plus) sont vérifiés pendant
# que le tunnel actuel marche encore. Le premier qui répond passe en tête ;
# si aucun ne répond, l'ordre reste le même (le test peut être en cause).
CHECK_MAX=3
precheck() {
  local pos index id tried=0 silent_list=""
  for ((pos = 0; pos < ${#queue[@]} && tried < CHECK_MAX; pos++)); do
    index=${queue[$pos]}
    id=$(basename "${configs[$index]}" .conf)
    [ "$id" = "$old_id" ] && continue
    tried=$((tried + 1))
    if check_server "${configs[$index]}"; then
      if [ "$pos" -gt 0 ]; then
        queue=("$index" "${queue[@]:0:$pos}" "${queue[@]:$((pos + 1))}")
        say "vérifié à l'avance, sans réponse :${silent_list#,} ; passage à $(server_label "$id")"
      fi
      return 0
    fi
    silent_list="$silent_list, $(server_label "$id")"
  done
  if [ -n "$silent_list" ]; then say "vérifié à l'avance : aucune réponse, ordre gardé"; fi
  return 0
}

# Seulement si le tunnel actuel marche : sinon le test ne prouverait rien
if [ -n "$session" ] && [ -z "$silent" ] && [ "$order" != fixed ] && [ "$count" -gt 1 ] &&
   has_network; then
  precheck
fi

# Heure en millisecondes, pour mesurer la durée du changement
now_ms() {
  local t
  if [ -n "${EPOCHREALTIME:-}" ]; then
    t=${EPOCHREALTIME/[.,]/}
    echo $((10#$t / 1000))
  else
    perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000' 2>/dev/null ||
      echo $(($(date +%s) * 1000))
  fi
}

# Compte la fin de la session avant de couper
record_stats || true

# Rien ne sort en clair pendant le changement de serveur. Les noms des serveurs
# sont résolus en même temps.
protect() {
  if killswitch_enabled; then
    killswitch_on || true
  else
    killswitch_off
    endpoints >/dev/null
  fi
}

# Tunnel muet ou pas de réseau : les DNS ne répondraient pas
SAVED_FIRST=""
# Changement précédent interrompu : les DNS sont restés sur ceux du VPN
stale=""
if [ -z "$session" ] && [ -n "$(polluted_services)" ]; then stale=1; fi
if [ -n "$silent$stale" ] || ! has_network; then SAVED_FIRST=1; fi
protect

# DNS_KEPT : les services réseau ont peut-être encore le DNS du VPN. Entre deux
# serveurs, il reste en place : le remettre d'origine puis le reposer aussitôt
# prenait plusieurs secondes. Pas avec un tunnel muet : les noms des serveurs
# doivent alors être résolus sans lui.
DNS_KEPT=""
if [ -n "$session" ] && [ -z "$silent" ]; then
  # Avant la coupure ; les réglages d'origine déjà sauvegardés sont conservés
  backup_dns
  DNS_KEPT=1
fi

# Remet les DNS d'origine, s'ils ont pu être changés
release_dns() {
  [ -n "$DNS_KEPT" ] || return 0
  restore_dns
  DNS_KEPT=""
}

# Début de la coupure (ou de la connexion, s'il n'y avait pas de tunnel)
CUT_AT=$(now_ms)
for conf in "${configs[@]}"; do
  if [ -f "$RUN/$(basename "$conf" .conf).name" ]; then
    tunnel_down "$conf"
  fi
done
rm -f "$SHARE/status" "$SHARE/waiting"
unblock_ipv6
if [ -z "$DNS_KEPT" ]; then
  restore_dns
  backup_dns
fi

# Le serveur a peut-être changé d'adresse : nouvel essai sans le tunnel muet
if [ -n "$silent$stale" ] && has_network; then
  SAVED_FIRST=""
  protect
fi
SAVED_FIRST=1

# Monte un serveur. Si son adresse est un nom, wg-quick reçoit une copie avec
# l'adresse déjà résolue : les DNS peuvent être bloqués à ce moment-là.
mount_server() {
  local conf="$1" copy line ip changed="" unknown="" text="" code
  local pattern='^[[:space:]]*[Ee][Nn][Dd][Pp][Oo][Ii][Nn][Tt][[:space:]]*=[[:space:]]*([A-Za-z0-9.-]+):([0-9]+)[[:space:]]*$'
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ $pattern ]]; then
      ip=$(pick_ip "${BASH_REMATCH[1]}")
      if [ -n "$ip" ]; then
        # pick_ip s'exécute à part : BASH_REMATCH est intact
        line="Endpoint = $ip:${BASH_REMATCH[2]}"
        changed=1
      elif [[ ! "${BASH_REMATCH[1]}" =~ ^[0-9.]+$ ]]; then
        unknown=1
      fi
    fi
    text="$text$line"$'\n'
  done < "$conf"
  # Adresse encore inconnue, ou serveur sans DNS à lui : le DNS du serveur
  # précédent ne répondrait pas
  if [ -n "$unknown" ] || ! sets_dns "$conf"; then release_dns; fi
  DNS_KEPT=1
  if [ -z "$changed" ]; then
    tunnel_up "$conf"
    return
  fi
  copy="$DIR/run/$(basename "$conf")"
  (
    umask 077
    mkdir -p "$DIR/run"
    printf '%s' "$text" > "$copy"
  )
  tunnel_up "$copy"
  code=$?
  rm -f "$copy"
  return "$code"
}

# Pannes des dernières 24 h, une ligne « serveur date » chacune. Notées
# seulement quand un autre serveur a répondu : sinon, c'est plutôt Internet.
# Deux pannes en 24 h mettent le serveur de côté jusqu'à 24 h après la dernière.
BENCH_AFTER=2
BENCH_FOR=86400
record_failures() {
  local id="$1" name now seen=" " before
  [ "$order" = fixed ] && return 0
  now=$(date +%s)
  for name in "${mute[@]}" "${down[@]}"; do
    [ -n "$name" ] && [ "$name" != "$id" ] || continue
    case "$seen" in *" $name "*) continue ;; esac
    seen="$seen$name "
    echo "$name $now" >> "$DIR/failures"
  done
  [ -f "$DIR/failures" ] || return 0
  before=$(awk -v now="$now" '$2 > now { print $1 }' "$SHARE/benched" 2>/dev/null)
  # Le serveur qui vient de répondre repart de zéro
  awk -v cut="$((now - BENCH_FOR))" -v id="$id" '$2 > cut && $1 != id' \
    "$DIR/failures" > "$DIR/failures.new"
  mv -f "$DIR/failures.new" "$DIR/failures"
  awk -v n="$BENCH_AFTER" -v span="$BENCH_FOR" '
    { count[$1]++; if ($2 > last[$1]) last[$1] = $2 }
    END { for (s in count) if (count[s] >= n) print s, last[s] + span }
  ' "$DIR/failures" > "$SHARE/benched.new"
  chmod 644 "$SHARE/benched.new"
  mv -f "$SHARE/benched.new" "$SHARE/benched"
  while read -r name _; do
    grep -qxF -- "$name" <<< "$before" || say "mis de côté pour 24 h (pannes répétées) : $(server_label "$name")"
  done < "$SHARE/benched"
}

# Le serveur a répondu
connected() {
  local id="$1" iface="$2" name
  printf '%s\t%s\t%s\n' "$id" "$iface" "$(date +%s)" > "$SHARE/status"
  chmod 644 "$SHARE/status"
  # Signalés seulement maintenant : si aucun serveur ne répond, le problème
  # vient plutôt de la connexion Internet
  if [ ! -f "$DIR/alerted" ]; then
    for name in "${mute[@]}"; do
      [ "$name" != "$id" ] && say "serveur injoignable : $(server_label "$name")" >&2
    done
  fi
  say "connecté : $(server_label "$id")"
  # Durée sans tunnel, au dixième de seconde
  local spent=$(($(now_ms) - CUT_AT))
  [ "$spent" -ge 0 ] || spent=0
  if [ -n "$old_id" ]; then
    say "changement de serveur en $((spent / 1000)),$((spent % 1000 / 100)) s"
  else
    say "connexion en $((spent / 1000)),$((spent % 1000 / 100)) s"
  fi
  record_failures "$id"
  rm -f "$DIR/alerted"
  if killswitch_enabled; then
    if [ -n "$iface" ]; then
      killswitch_on "$iface" || true
    else
      say "ÉCHEC : interface du tunnel inconnue, trafic bloqué" >&2
    fi
  fi
  exit 0
}

# Garde un tunnel sans réponse : rien ne sort avec la vraie adresse, et stats.sh
# vérifie chaque minute si le serveur répond de nouveau
hold() {
  local id="$1" iface="$2"
  printf '%s\t%s\t%s\n' "$id" "$iface" "$(date +%s)" > "$SHARE/waiting"
  chmod 644 "$SHARE/waiting"
  if killswitch_enabled; then killswitch_on "$iface" || true; fi
  if ! has_network; then
    say "pas de réseau : tunnel gardé en attente ($(server_label "$id"))"
  elif [ -f "$DIR/alerted" ]; then
    say "toujours aucune réponse, tunnel gardé en attente ($(server_label "$id"))"
  else
    : > "$DIR/alerted"
    say "ÉCHEC : aucune réponse, tunnel gardé en attente" >&2
  fi
  exit 0
}

# Serveurs muets essayés avant de s'arrêter : au-delà, c'est sûrement la
# connexion Internet, et chaque essai muet prend une quinzaine de secondes
MAX_MUTE=5

# Serveurs restés sans réponse, dont celui qu'on vient de quitter
mute=()
# Serveurs qui n'ont pas pu être montés
down=()
if [ -n "$requested" ] && [ "$order" != fixed ]; then mute=("$old_id"); fi

tries=0 left=${#queue[@]} fallback=""
for index in "${queue[@]}"; do
  left=$((left - 1))
  conf=${configs[$index]}
  id=$(basename "$conf" .conf)
  if mount_server "$conf"; then
    echo "$index" > "$DIR/index"
    iface=$(cat "$RUN/$id.name" 2>/dev/null)
    block_ipv6
    # wg-quick réussit même si le serveur ne répond pas : on le vérifie
    if [ -z "$iface" ] || probe "$iface" 0; then connected "$id" "$iface"; fi
    say "sans réponse : $(server_label "$id")"
    tries=$((tries + 1))
    if [ "$left" -eq 0 ] || [ "$tries" -ge "$MAX_MUTE" ] || ! has_network; then
      hold "$id" "$iface"
    fi
    mute+=("$id")
    fallback=$index
    tunnel_down "$conf"
    unblock_ipv6
  else
    say "serveur injoignable : $(server_label "$id")" >&2
    down+=("$id")
  fi
done

# Les derniers serveurs n'ont pas pu être montés : mieux vaut attendre sur un
# serveur muet que rester sans tunnel
if [ -n "$fallback" ]; then
  id=$(basename "${configs[$fallback]}" .conf)
  if mount_server "${configs[$fallback]}"; then
    echo "$fallback" > "$DIR/index"
    iface=$(cat "$RUN/$id.name" 2>/dev/null)
    block_ipv6
    if [ -z "$iface" ]; then connected "$id" ""; fi
    hold "$id" "$iface"
  fi
fi
# Plus aucun tunnel : retour aux DNS d'origine
release_dns

if killswitch_enabled; then
  say "ÉCHEC : aucun serveur joignable, trafic bloqué jusqu'à l'arrêt du VPN" >&2
else
  say "ÉCHEC : aucun serveur joignable, VPN coupé" >&2
fi
exit 1
