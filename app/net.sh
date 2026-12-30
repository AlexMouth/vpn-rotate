# Sauvegarde et restauration des DNS, blocage de l'IPv6 hors tunnel, blocage
# hors VPN et surveillance du serveur (inclus par rotate.sh, control.sh et stats.sh).
# wg-quick restaure les DNS en arrière-plan : lors d'une rotation, le tunnel
# suivant pouvait mémoriser le DNS du VPN comme réglage "d'origine".
# Nécessite les variables DIR et SHARE (RUN pour read_tunnel, follow_network et tunnel_down,
# PLIST pour start_resume).

services() {
  networksetup -listallnetworkservices | tail -n +2 | sed 's/^\*//'
}

# Adresses DNS déclarées dans les fichiers .conf, une par ligne
tunnel_dns() {
  cat "$DIR"/*.conf 2>/dev/null |
    awk -F= 'tolower($1) ~ /^[ \t]*dns[ \t]*$/ { sub(/#.*/, "", $2); print $2 }' |
    tr ', \t\r' '\n\n\n\n' | grep -E '^[0-9a-fA-F]*[.:][0-9a-fA-F.:]+$' | sort -u
}

uses_tunnel_dns() {
  local wanted
  wanted=$(tunnel_dns)
  [ -n "$wanted" ] && networksetup -getdnsservers "$1" | grep -qxF "$wanted"
}

# Valeurs actuelles sur une ligne, ou "Empty" (automatique)
current_setting() {
  local out
  out=$(networksetup "$1" "$2")
  case "$out" in
    *"aren't any"*) echo Empty ;;
    *) echo "$out" | tr '\n' ' ' ;;
  esac
}

# À appeler avant de monter un tunnel
backup_dns() {
  local file="$SHARE/dns-backup.tsv" new="$SHARE/dns-backup.new" service
  : > "$new"
  while IFS= read -r service; do
    if uses_tunnel_dns "$service"; then
      # Réglage déjà pollué : on conserve l'ancienne sauvegarde
      awk -F '\t' -v s="$service" '$1 == s' "$file" 2>/dev/null >> "$new"
    else
      printf '%s\t%s\t%s\n' "$service" \
        "$(current_setting -getdnsservers "$service")" \
        "$(current_setting -getsearchdomains "$service")" >> "$new"
    fi
  done < <(services)
  mv "$new" "$file"
}

# Attend la fin des surveillants lancés par "wg-quick up" : ils modifient
# encore les DNS après la coupure, même une fois "route -n monitor" arrêté.
wait_monitors() {
  local pattern="wg-quick up $DIR/" i
  for ((i = 0; i < 60; i++)); do
    pgrep -f "$pattern" >/dev/null || return 0
    sleep 0.5
  done
  pkill -9 -f "$pattern" || true
  echo "$(date '+%F %T') surveillant wg-quick bloqué : arrêt forcé"
}

restore_pass() {
  local file="$SHARE/dns-backup.tsv" service dns search names=""
  while IFS= read -r service; do
    uses_tunnel_dns "$service" || continue
    dns=$(awk -F '\t' -v s="$service" '$1 == s { print $2 }' "$file" 2>/dev/null || true)
    search=$(awk -F '\t' -v s="$service" '$1 == s { print $3 }' "$file" 2>/dev/null || true)
    # Découpage volontaire : plusieurs adresses possibles
    networksetup -setdnsservers "$service" ${dns:-Empty} || continue
    networksetup -setsearchdomains "$service" ${search:-Empty} || continue
    names="$names, $service"
  done < <(services)
  if [ -n "$names" ]; then echo "$(date '+%F %T') DNS restaurés : ${names#, }"; fi
}

polluted_services() {
  local service
  while IFS= read -r service; do
    if uses_tunnel_dns "$service"; then echo "$service"; fi
  done < <(services)
}

# Lance wg-quick sans remplir le journal du détail de chaque commande : le texte
# complet n'est gardé que si wg-quick échoue. Un fichier et non un tube : le
# surveillant lancé par "wg-quick up" continue après lui.
quiet_wg() {
  local out="$DIR/run/output" code=0
  (umask 077; mkdir -p "$DIR/run"; : > "$out")
  "$@" > "$out" 2>&1 || code=$?
  if [ "$code" -eq 0 ]; then
    grep -vE '^\[[#+]\] |^route: writing to routing socket: ' "$out" || true
  else
    cat "$out"
  fi
  rm -f "$out"
  return "$code"
}

# Remplace networksetup dans "wg-quick up" et son surveillant, qui réécrivaient
# les DNS et les domaines de chaque service réseau, même déjà bons (lent) :
# - lecture : les réglages d'origine viennent de la sauvegarde, pour que le
#   surveillant ne prenne jamais le DNS du VPN pour un réglage d'origine ;
# - écriture : seulement si la valeur change.
# Exécuté par wg-quick : ne dépend que de VPNROTATE_DNS.
wg_networksetup() {
  local now col=2
  case "$1" in
    -getdnsservers|-getsearchdomains)
      if [ "$1" = -getsearchdomains ]; then col=3; fi
      now=$(awk -F '\t' -v s="$2" -v c="$col" '$1 == s { print $c; exit }' "$VPNROTATE_DNS" 2>/dev/null || true)
      # Découpage volontaire : une valeur par ligne, comme networksetup
      if [ -n "$now" ]; then printf '%s\n' $now; return 0; fi
      ;;
    -setdnsservers|-setsearchdomains)
      now=$(command networksetup "-get${1#-set}" "$2" 2>/dev/null || true)
      case "$now" in *"aren't any"*) now=Empty ;; esac
      if [ "$now" = "$(printf '%s\n' "${@:3}")" ]; then return 0; fi
      ;;
  esac
  command networksetup "$@"
}

# Monte un tunnel : tunnel_up fichier.conf. La fonction est transmise à wg-quick
# par l'environnement, sous le nom de la commande qu'elle remplace.
tunnel_up() {
  local body
  body=$(declare -f wg_networksetup)
  quiet_wg env "VPNROTATE_DNS=$SHARE/dns-backup.tsv" \
    "BASH_FUNC_networksetup%%=() {${body#*\{}" wg-quick up "$1"
}

# Vrai si ce fichier .conf donne au moins une adresse DNS
sets_dns() {
  awk -F= 'tolower($1) ~ /^[ \t]*dns[ \t]*$/ { sub(/#.*/, "", $2); print $2 }' "$1" |
    tr ', \t\r' '\n\n\n\n' | grep -qE '^[0-9.]+$|:'
}

# Coupe un tunnel en quelques dixièmes de seconde : tunnel_down fichier.conf.
# Le surveillant de "wg-quick up" est arrêté net avant la coupure (SIGKILL : son
# nettoyage ne s'exécute pas). Ce nettoyage réécrivait les DNS de chaque service
# réseau, souvent plusieurs fois, et retardait chaque changement d'environ 9 s.
# restore_dns remet les DNS, et les routes directes vers le serveur sont
# retirées ici, comme le faisait le surveillant.
tunnel_down() {
  local conf="$1" iface eps ep ip family code
  iface=$(cat "$RUN/$(basename "$conf" .conf).name" 2>/dev/null)
  if [[ "$iface" =~ ^utun[0-9]+$ ]]; then
    eps=$(wg show "$iface" endpoints 2>/dev/null | awk '{ print $2 }')
  fi
  pkill -9 -f "wg-quick up $DIR/" 2>/dev/null || true
  code=0
  quiet_wg wg-quick down "$conf" || code=$?
  for ep in $eps; do
    case "$ep" in
      \[*\]:*) ip=${ep#\[}; ip=${ip%%\]*}; family=inet6 ;;
      *.*:*) ip=${ep%:*}; family=inet ;;
      *) continue ;;
    esac
    # Seulement la route fixe posée par wg-quick vers ce serveur
    route -n get "-$family" "$ip" 2>/dev/null </dev/null | awk -v ip="$ip" '
      $1 == "destination:" { dest = $2 }
      $1 == "flags:" { ok = /[<,]HOST[,>]/ && /[<,]STATIC[,>]/ }
      END { exit !(ok && dest == ip) }' || continue
    route -q -n delete "-$family" "$ip" >/dev/null 2>&1 </dev/null || true
  done
  return "$code"
}

# À appeler après avoir coupé un tunnel
restore_dns() {
  wait_monitors
  for _ in 1 2 3; do
    restore_pass
    [ -z "$(polluted_services)" ] && return 0
    sleep 1
  done
  echo "$(date '+%F %T') ÉCHEC : DNS du VPN encore présents"
}

# Si le fichier ne donne qu'une adresse IPv4, wg-quick ne peut pas router
# l'IPv6 dans le tunnel, et ce trafic sortirait avec la vraie adresse. Ces deux
# routes le refusent, les applications repassent aussitôt en IPv4 (donc dans le
# VPN). Non permanentes : un redémarrage les efface. Le réseau local reste joignable.
ipv6_reject_route() {
  netstat -rn -f inet6 2>/dev/null |
    awk -v d="$1" '$1 == d && $2 == "::1" && $3 ~ /R/ { found = 1 } END { exit !found }'
}

# À appeler une fois le tunnel monté ; sans effet s'il transporte déjà l'IPv6
block_ipv6() {
  local net routes done=""
  # Une seule lecture de la table (appelé chaque minute)
  routes=$(netstat -rn -f inet6 2>/dev/null | awk '{ print $1 }')
  for net in ::/1 8000::/1; do
    if grep -qxF -- "$net" <<< "$routes"; then
      continue
    fi
    if route -q -n add -inet6 "$net" ::1 -reject >/dev/null 2>&1 && ipv6_reject_route "$net"; then
      done=1
    else
      echo "$(date '+%F %T') ÉCHEC : IPv6 non bloqué : $net"
    fi
  done
  if [ -n "$done" ]; then echo "$(date '+%F %T') IPv6 hors tunnel bloqué"; fi
}

# N'enlève que les routes de refus posées par block_ipv6
unblock_ipv6() {
  local net done=""
  for net in ::/1 8000::/1; do
    ipv6_reject_route "$net" || continue
    if route -q -n delete -inet6 "$net" >/dev/null 2>&1; then
      done=1
    else
      echo "$(date '+%F %T') ÉCHEC : IPv6 toujours bloqué : $net"
    fi
  done
  if [ -n "$done" ]; then echo "$(date '+%F %T') IPv6 rétabli"; fi
}

# Blocage hors VPN (kill switch) : règles du pare-feu pf de macOS, chargées
# dans une ancre que /etc/pf.conf inclut déjà. Seuls passent le tunnel actif,
# les serveurs WireGuard (pour monter le tunnel suivant) et le réseau local.
# Non permanent : un redémarrage l'efface, la rotation le remet au démarrage.
PF_ANCHOR="com.apple/250.VPNRotate"

# Adresses déjà connues d'un nom : saved_ips nom [dossier des .conf]
saved_ips() {
  awk -v h="$1" '$1 == h { print $2 }' "${2:-$DIR}/hosts" 2>/dev/null
}

# Adresses d'un nom, gardées dans le fichier hosts : une fois le blocage hors
# VPN en place ou le tunnel muet, les DNS ne répondent souvent plus.
# SAVED_FIRST non vide : les adresses gardées d'abord, sans attendre les DNS.
resolve() {
  local host="$1" dir="${2:-$DIR}" ips=""
  if [ -n "${SAVED_FIRST:-}" ]; then ips=$(saved_ips "$host" "$dir"); fi
  if [ -z "$ips" ]; then
    ips=$(dscacheutil -q host -a name "$host" 2>/dev/null |
      awk '/^ip(v6)?_address:/ && $2 ~ /^[0-9A-Fa-f:.]+$/ &&
        $2 !~ /^(0\.0\.0\.0|127\..*|::|::1)$/ { print $2 }' | sort -u)
    if [ -n "$ips" ]; then
      {
        awk -v h="$host" '$1 != h' "$dir/hosts" 2>/dev/null || true
        echo "$ips" | awk -v h="$host" '{ print h, $1 }'
      } > "$dir/hosts.new"
      chmod 600 "$dir/hosts.new"
      mv -f "$dir/hosts.new" "$dir/hosts"
    else
      ips=$(saved_ips "$host" "$dir")
    fi
  fi
  if [ -n "$ips" ]; then echo "$ips"; fi
}

# Adresse et port UDP de chaque serveur, un par ligne : "adresse port".
# Les noms sont résolus tout de suite, tant que le réseau est ouvert.
endpoints() {
  local dir="${1:-$DIR}" files value host port
  files=("$dir"/*.conf)
  [ -e "${files[0]}" ] || return 0
  awk -F= 'tolower($1) ~ /^[ \t]*endpoint[ \t]*$/ { v = $2; gsub(/[ \t\r]/, "", v); print v }' \
    "${files[@]}" 2>/dev/null | sort -u |
  while IFS= read -r value; do
    case "$value" in
      \[*\]:*) host=${value#\[}; host=${host%%\]*}; port=${value##*\]:} ;;
      *:*) host=${value%:*}; port=${value##*:} ;;
      *) continue ;;
    esac
    [[ "$port" =~ ^[0-9]{1,5}$ ]] || continue
    if [[ "$host" =~ ^[0-9.]+$ || "$host" =~ ^[0-9A-Fa-f:]+$ ]]; then
      echo "$host $port"
    elif [[ "$host" =~ ^[A-Za-z0-9.-]+$ ]]; then
      resolve "$host" "$dir" | awk -v p="$port" '{ print $1, p }'
    fi
  done | sort -u
}

# Règles pf ; lit les serveurs sur l'entrée. Sans interface : tout est coupé
# sauf les serveurs et le réseau local (moment du changement de serveur).
pf_rules() {
  local iface="$1" ip port
  echo "pass out quick on lo0 all"
  if [ -n "$iface" ]; then echo "pass out quick on $iface all"; fi
  while read -r ip port; do
    if [ -n "$port" ]; then echo "pass out quick proto udp to $ip port $port"; fi
  done
  echo "pass out quick inet to { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 }"
  echo "pass out quick inet proto udp from any port 68 to any port 67"
  echo "pass out quick inet6 to { fe80::/10, ff00::/8 }"
  echo "block return out quick all"
}

# Identifie le démarrage en cours : un jeton pf ne survit pas au redémarrage
boot_id() {
  sysctl -n kern.boottime 2>/dev/null | sed -n 's/^{ sec = \([0-9]*\).*/\1/p'
}

# Identifiant du démarrage du Mac. Contrairement à boot_id, il ne vient pas de l'heure.
boot_session() {
  sysctl -n kern.bootsessionuuid 2>/dev/null
}

# Durée maximale d'une pause (s)
PAUSE_MAX=3600

# Vrai si la pause est en cours. Dans le doute (fichier illisible, Mac redémarré,
# heure incohérente), elle est finie : le VPN doit reprendre.
pause_active() {
  local start="" end="" boot="" now
  { read -r start end boot < "$SHARE/paused"; } 2>/dev/null || return 1
  [[ "$start" =~ ^[1-9][0-9]{0,11}$ ]] && [[ "$end" =~ ^[1-9][0-9]{0,11}$ ]] || return 1
  [ -n "$boot" ] && [ "$boot" = "$(boot_session)" ] || return 1
  now=$(date +%s)
  [ $((end - start)) -le "$PAUSE_MAX" ] && [ "$now" -ge "$start" ] && [ "$now" -lt "$end" ]
}

# Durée maximale d'un report de changement (s), renouvelé par l'application
HOLD_MAX=1800

# Vrai si l'application demande d'attendre avant le prochain changement de serveur
# (appel ou gros téléchargement). Dans le doute, le report est fini.
hold_active() {
  local end="" boot="" now
  { read -r end boot < "$SHARE/hold"; } 2>/dev/null || return 1
  [[ "$end" =~ ^[1-9][0-9]{0,11}$ ]] || return 1
  [ -n "$boot" ] && [ "$boot" = "$(boot_session)" ] || return 1
  now=$(date +%s)
  [ "$now" -lt "$end" ] && [ $((end - now)) -le "$HOLD_MAX" ]
}

# Relance rotate.sh tout de suite et remet son minuteur à zéro
restart_rotation() {
  launchctl bootout system/local.vpnrotate 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    launchctl bootstrap system "$PLIST" 2>/dev/null && return 0
    sleep 0.5
  done
  return 1
}

# Lance rotate.sh, qui supprime le fichier de pause. Pendant une pause, son
# service n'est pas chargé ; s'il l'est déjà, il suffit de le lancer.
start_resume() {
  launchctl bootstrap system "$PLIST" 2>/dev/null ||
    launchctl kickstart system/local.vpnrotate >/dev/null 2>&1
}

# Vrai si pf applique vraiment le blocage : pare-feu actif, nos règles lues par
# les règles principales, tout refusé par défaut et ce tunnel seul autorisé.
killswitch_works() {
  local iface="$1" rules
  pfctl -s info 2>/dev/null | grep -q '^Status: Enabled' || return 1
  pfctl -s rules 2>/dev/null | grep -q '^anchor "com\.apple/\*"' || return 1
  rules=$(pfctl -a "$PF_ANCHOR" -s rules 2>/dev/null) || return 1
  grep -q '^block .*out quick all' <<< "$rules" || return 1
  [ -z "$iface" ] || grep -q "^pass out quick on $iface " <<< "$rules"
}

# État réel du blocage, lu par l'application : note_killswitch ok|ko
note_killswitch() {
  { printf '%s %s\n' "$1" "$(date +%s)" > "$SHARE/killswitch.new" &&
    chmod 644 "$SHARE/killswitch.new" &&
    mv -f "$SHARE/killswitch.new" "$SHARE/killswitch"; } 2>/dev/null || true
}

# Contrôle le blocage et note le résultat. Un échec n'est écrit dans le journal
# qu'une fois, jusqu'à ce que le blocage remarche ou que le VPN soit arrêté.
verify_killswitch() {
  if killswitch_works "$1"; then
    note_killswitch ok
    return 0
  fi
  if ! grep -q '^ko ' "$SHARE/killswitch" 2>/dev/null; then
    echo "$(date '+%F %T') ÉCHEC : le pare-feu du Mac n'applique pas le blocage hors VPN"
  fi
  note_killswitch ko
  return 1
}

# killswitch_on [interface du tunnel] [dossier des .conf]
killswitch_on() {
  local iface="$1" dir="${2:-$DIR}" token="" saved="" boot
  if [ -n "$iface" ] && ! [[ "$iface" =~ ^utun[0-9]+$ ]]; then
    echo "$(date '+%F %T') ÉCHEC : interface du tunnel inattendue ($iface)"
    iface=""
  fi
  if ! endpoints "$dir" | pf_rules "$iface" | pfctl -q -a "$PF_ANCHOR" -f - 2>/dev/null; then
    if ! grep -q '^ko ' "$SHARE/killswitch" 2>/dev/null; then
      echo "$(date '+%F %T') ÉCHEC : blocage hors VPN impossible (pfctl)"
    fi
    note_killswitch ko
    return 1
  fi
  boot=$(boot_id)
  { read -r token saved < "$H/pf-token"; } 2>/dev/null || true
  # pf est activé une seule fois par démarrage ; le jeton permet de rendre
  # la main sans couper pf s'il sert aussi à autre chose
  if [ -z "$token" ] || [ "$saved" != "$boot" ] ||
    ! pfctl -s info 2>/dev/null | grep -q '^Status: Enabled'; then
    token=$(pfctl -E 2>&1 | awk '/^Token/ { print $NF }')
    printf '%s %s\n' "$token" "$boot" > "$H/pf-token"
    chmod 600 "$H/pf-token"
    echo "$(date '+%F %T') blocage hors VPN activé"
  fi
  verify_killswitch "$iface"
}

killswitch_off() {
  local token="" saved=""
  rm -f "$SHARE/killswitch" "$SHARE/killswitch.new"
  pfctl -q -a "$PF_ANCHOR" -F all 2>/dev/null || true
  [ -f "$H/pf-token" ] || return 0
  { read -r token saved < "$H/pf-token"; } 2>/dev/null || true
  if [ -n "$token" ] && [ "$saved" = "$(boot_id)" ]; then
    pfctl -q -X "$token" 2>/dev/null || true
  fi
  rm -f "$H/pf-token"
  echo "$(date '+%F %T') blocage hors VPN retiré"
}

killswitch_enabled() {
  [ "$(cat "$DIR/killswitch" 2>/dev/null)" = on ]
}

# État du réseau après l'arrêt, consigné dans le journal
diagnostic() {
  local dns=OK ip=KO name=KO iface
  [ -z "$(polluted_services)" ] || dns=KO
  iface=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }') || true
  if ping -c 1 -t 3 1.1.1.1 >/dev/null 2>&1; then ip=OK; fi
  if dscacheutil -q host -a name apple.com 2>/dev/null | grep -q ip_address; then name=OK; fi
  echo "$(date '+%F %T') vérification : DNS $dns, accès IP $ip, résolution $name, interface ${iface:-aucune}"
}

# Passerelle principale et son interface (inet ou inet6). Les routes limitées à
# une interface (I) et celles des tunnels ne comptent pas.
gateway() {
  netstat -rn -f "$1" 2>/dev/null |
    awk '$1 == "default" && $2 !~ /^link#/ && $3 !~ /I/ && $4 !~ /^(utun|lo)/ { print $2, $4; exit }'
}

# Faux seulement si le Mac n'est relié à aucun réseau
has_network() {
  { netstat -rn -f inet; netstat -rn -f inet6; } 2>/dev/null |
    awk '$1 == "default" && $4 !~ /^(utun|lo)/ { found = 1 } END { exit !found }'
}

# Lit un fichier d'état (status ou waiting) dans tun_id, tun_iface et tun_since.
# Vrai si ce tunnel existe encore.
read_tunnel() {
  tun_id="" tun_iface="" tun_since=""
  { IFS=$'\t' read -r tun_id tun_iface tun_since < "$1"; } 2>/dev/null || return 1
  [ -n "$tun_iface" ] && [ "$(cat "$RUN/$tun_id.name" 2>/dev/null)" = "$tun_iface" ] || return 1
  wg show "$tun_iface" >/dev/null 2>&1
}

server_label() {
  local name
  name=$(awk -F '\t' -v id="$1" '$1 == id { print $2 }' "$SHARE/names.tsv" 2>/dev/null)
  echo "${name:-$1}"
}

# Date (epoch) de la dernière négociation réussie avec le serveur, 0 si aucune
last_handshake() {
  wg show "$1" latest-handshakes 2>/dev/null |
    awk '$2 + 0 > m { m = $2 + 0 } END { printf "%.0f\n", m }'
}

# Demande une négociation : passer le keepalive de 0 à une valeur envoie aussitôt
# un paquet, et WireGuard renégocie si la clé de session a plus de 3 minutes.
# Le réglage d'origine est remis ensuite.
poke() {
  local iface="$1" peer keep
  wg show "$iface" persistent-keepalive 2>/dev/null |
  while read -r peer keep; do
    [[ "$keep" =~ ^[0-9]+$ ]] || keep=0
    wg set "$iface" peer "$peer" persistent-keepalive 0 </dev/null
    wg set "$iface" peer "$peer" persistent-keepalive 25 </dev/null
    wg set "$iface" peer "$peer" persistent-keepalive "$keep" </dev/null
  done 2>/dev/null
}

# probe interface [négociation déjà connue] : vrai si une nouvelle négociation
# aboutit en 15 secondes environ. Vérifié 5 fois par seconde : la réponse d'un
# serveur arrive en général en moins d'un quart de seconde.
probe() {
  local iface="$1" before="${2:-}" seen i
  [ -n "$before" ] || before=$(last_handshake "$iface")
  poke "$iface"
  for ((i = 0; i < 75; i++)); do
    seen=$(last_handshake "$iface")
    if [ "$seen" -gt 0 ] && [ "$seen" -ne "$before" ]; then return 0; fi
    sleep 0.2
    wg show "$iface" >/dev/null 2>&1 || return 1
  done
  return 1
}

# Une clé de session dure 3 minutes : avant, une négociation ne peut pas être
# demandée. L'horloge de WireGuard s'arrête pendant la veille, d'où le réveil.
PROBE_AFTER=185

# Vrai tant que rien ne prouve que le serveur ne répond plus
server_alive() {
  local last wake now
  last=$(last_handshake "$1")
  wake=$(sysctl -n kern.waketime 2>/dev/null | sed -n 's/^{ sec = \([0-9]*\).*/\1/p')
  if [ "${wake:-0}" -gt "$last" ]; then last=$wake; fi
  now=$(date +%s)
  if [ $((now - last)) -lt "$PROBE_AFTER" ]; then return 0; fi
  probe "$1"
}

# Vrai si tout le trafic IPv4 passe par ce tunnel (sinon le test d'Internet n'a pas de sens)
full_tunnel() {
  netstat -rn -f inet 2>/dev/null |
    awk -v i="$1" '$1 == "0/1" && $4 == i { found = 1 } END { exit !found }'
}

# Vrai si Internet répond à travers le tunnel : un ping, ou une connexion web si
# le ping est filtré. Faux seulement si tout échoue.
passes_traffic() {
  local iface="$1" host
  full_tunnel "$iface" || return 0
  for host in 1.1.1.1 9.9.9.9; do
    ping -b "$iface" -c 1 -t 3 "$host" >/dev/null 2>&1 && return 0
  done
  for host in 1.1.1.1 9.9.9.9; do
    nc -z -G 3 -w 3 -b "$iface" "$host" 443 >/dev/null 2>&1 </dev/null && return 0
  done
  return 1
}

# La route vers le serveur est fixée au moment de la connexion et peut rester
# sur le Wi-Fi alors que le câble est devenu la connexion principale (wg-quick
# ne la change que si l'adresse de la passerelle change). On la déplace.
follow_network() {
  local iface="$1" id="$2" ep ip family net gw dev info current
  wg show "$iface" endpoints 2>/dev/null | awk '{ print $2 }' | sort -u |
  while IFS= read -r ep; do
    case "$ep" in
      \[*\]:*) ip=${ep#\[}; ip=${ip%%\]*}; family=inet6; net=::/1 ;;
      *.*:*) ip=${ep%:*}; family=inet; net=0/1 ;;
      *) continue ;;
    esac
    # Sans tout le trafic dans le tunnel, wg-quick ne pose pas cette route
    netstat -rn -f "$family" 2>/dev/null |
      awk -v n="$net" -v i="$iface" '$1 == n && $4 == i { found = 1 } END { exit !found }' || continue
    read -r gw dev <<< "$(gateway "$family")"
    [ -n "$dev" ] || continue
    info=$(route -n get "-$family" "$ip" 2>/dev/null </dev/null)
    current=$(echo "$info" | awk -v ip="$ip" '
      $1 == "destination:" { dest = $2 }
      $1 == "interface:" { dev = $2 }
      $1 == "flags:" { ok = /[<,]HOST[,>]/ && /[<,]STATIC[,>]/ }
      END { if (ok && dest == ip) print dev }')
    if [ "$current" = "$dev" ]; then rm -f "$DIR/route-tried"; continue; fi
    case "$current" in ""|lo*|"$iface") continue ;; esac
    # Déjà essayé sans effet : inutile de recommencer chaque minute
    if grep -qxF "$ip $dev" "$DIR/route-tried" 2>/dev/null; then continue; fi

    route -q -n delete "-$family" "$ip" >/dev/null 2>&1 </dev/null
    route -q -n add "-$family" "$ip" -gateway "$gw" >/dev/null 2>&1 </dev/null ||
      route -q -n add "-$family" "$ip" -gateway "$gw" >/dev/null 2>&1 </dev/null
    # Tunnel coupé entre-temps : plus personne n'enlèverait cette route
    if [ "$(cat "$RUN/$id.name" 2>/dev/null)" != "$iface" ]; then
      route -q -n delete "-$family" "$ip" >/dev/null 2>&1 </dev/null
      break
    fi
    info=$(route -n get "-$family" "$ip" 2>/dev/null </dev/null | awk '$1 == "interface:" { print $2 }')
    if [ "$info" = "$dev" ]; then
      echo "$(date '+%F %T') connexion principale changée : le VPN passe de $current à $dev"
    else
      echo "$ip $dev" >> "$DIR/route-tried"
      echo "$(date '+%F %T') le VPN n'a pas pu passer de $current à $dev"
    fi
  done
}
