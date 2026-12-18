#!/bin/bash
# genx-orphan-legs (from fusco-orphan-legs v2, 2026-12-03): hang up frozen agent webphone legs
# (no RTP received for 45 s, leg older than 5 min) when
#   orphan = the agent is not live on THIS sip server, or
#   dup    = the agent IS live here but the same phone has another leg on this server that is receiving audio.
# A frozen leg that is the agent's ONLY leg here is never hung up: logged once as ALERT.
# Only phones with is_webphone=Y on this server are considered.
# Dry-run unless /etc/genx-orphan-legs.enforce exists. Rollback: rm /etc/cron.d/genx-orphan-legs.
exec 9>/run/genx-orphan-legs.lock; flock -n 9 || exit 0
LOG=/var/log/genx-orphan-legs.log; CONF=/etc/astguiclient.conf
get(){ grep -E "^$1[[:space:]]*=>" "$CONF" | head -1 | sed -E 's/^[^>]*>[[:space:]]*//; s/[[:space:]]*$//'; }
MYIP=$(get VARserver_ip); [ -n "$MYIP" ] || exit 0
CNF=$(mktemp /dev/shm/gol.XXXXXX); chmod 600 "$CNF"; trap 'rm -f "$CNF"' EXIT
printf '[client]\nuser=%s\npassword=%s\nhost=%s\nport=%s\n' "$(get VARDB_user)" "$(get VARDB_pass)" "$(get VARDB_server)" "$(get VARDB_port)" > "$CNF"
q(){ timeout 15 mysql --defaults-extra-file="$CNF" -N -B "$(get VARDB_database)" -e "$1"; }
# a failed query stops the run; an empty live list is valid (nobody logged in -> every frozen leg is an orphan)
LIVE=$(q "select substring_index(extension,'/',-1),server_ip from vicidial_live_agents where last_update_time > now() - interval 120 second") || exit 0
WEB=$(q "select extension from phones where server_ip='$MYIP' and is_webphone='Y'") || exit 0
[ -n "$WEB" ] || exit 0
declare -A L W
while read -r e i; do [ -n "$e" ] && L[$e]=$i; done <<< "$LIVE"
while read -r e; do [ -n "$e" ] && W[$e]=1; done <<< "$WEB"
snap(){ asterisk -rx "sip show channelstats" | awk 'NR>1 && $3 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/ {print $2,$3,$4}'; }   # callid dur recv(raw, may end in K)
S1=$(snap); [ -n "$S1" ] || exit 0
sleep 45; S2=$(snap)
[ -n "$S2" ] || exit 0
CH=$(asterisk -rx "sip show channels" | awk 'NR>1{print $3,$2}')   # callid(15) ext
ext_of(){ awk -v c="$1" 'index($1,c)==1{print $2}' <<< "$CH" | head -1; }
# phones that have at least one leg receiving audio on this server
declare -A MOV
while read -r cid dur r; do
  [ -n "$cid" ] || continue
  r2=$(awk -v c="$cid" '$1==c{print $3}' <<< "$S2"); [ -n "$r2" ] && [ "$r2" != "$r" ] || continue
  e=$(ext_of "$cid"); [ -n "$e" ] && MOV[$e]=1
done <<< "$S1"
MODE=DRY; [ -e /etc/genx-orphan-legs.enforce ] && MODE=ENFORCE
while read -r cid dur r; do
  [ -n "$cid" ] || continue
  r2=$(awk -v c="$cid" '$1==c{print $3}' <<< "$S2"); [ "$r2" = "$r" ] || continue      # recv must be unchanged over 45 s
  IFS=: read -r hh mm ss <<< "$dur"; age=$((10#$hh*3600+10#$mm*60+10#$ss)); [ "$age" -ge 300 ] || continue
  full=$(awk -v c="$cid" 'index($1,c)==1{print $1}' <<< "$CH" | head -1); ext=$(ext_of "$cid")
  [ -n "$ext" ] && [ -n "${W[$ext]}" ] || continue                                      # webphones on this server only
  ch=$(asterisk -rx "sip show channel $full" | awk '/Owner channel ID/{print $NF}'); [[ "$ch" == SIP/${ext}-* ]] || continue
  if [ "${L[$ext]:-none}" = "$MYIP" ]; then
    if [ -n "${MOV[$ext]}" ]; then why=dup
    else grep -q "ALERT frozen-only-leg $ch " "$LOG" 2>/dev/null || echo "$(date '+%F %T') ALERT frozen-only-leg $ch ext=$ext age=${age}s recv=$r (agent live here, not hung up)" >> "$LOG"; continue
    fi
  else why=orphan
  fi
  echo "$(date '+%F %T') $MODE hangup $ch ext=$ext age=${age}s recv=$r live=${L[$ext]:-none} why=$why" >> "$LOG"
  [ "$MODE" = ENFORCE ] && asterisk -rx "channel request hangup $ch" >/dev/null
done <<< "$S1"
exit 0
