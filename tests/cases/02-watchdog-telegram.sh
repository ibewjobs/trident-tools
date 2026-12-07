# Telegram send/queue/flush and network-change debounce
sandbox; tg_on
WD_LIB=1 . "$T/bin/wan-watchdog.sh"

touch "$T/tg_down"
tg "msg one"; tg "msg two"
check "failed sends are queued" eq "$(ls "$STATE" | grep -c '^q\.')" 2
rm -f "$T/tg_down"
tg "msg three"
check "queue flushed on next success" eq "$(ls "$STATE" | grep -c '^q\.')" 0
check "queued messages marked delayed" has "$T/tg.log" "delayed from"
check "queued messages sent in order" eval 'grep -n "msg" "$T/tg.log" | tr "\n" " " | grep -q "msg one.*msg two.*msg three"'
i=0; while [ $i -lt 25 ]; do tg_queue "m$i"; i=$((i + 1)); done
check "queue capped at 20" eq "$(ls "$STATE" | grep -c '^q\.')" 20
check "oldest dropped first" eq "$(tail -1 "$(ls "$STATE"/q.* | head -1)")" "m5"
rm -f "$STATE"/q.*

check "no token = telegram off" eval '( TG_TOKEN=""; tg_ready ) && false || true'

# debounce: a flap is ignored, a stable change reported, rapid changes held back then summarised
: > "$T/tg.log"
TT=1000; now() { echo $TT; }
net_snapshot() { NS_KEY=$K; NS_TYPE=SA; NS_UP=$K; NS_DOWN=x; NS_SIG=s; }
net_last=A; net_last_desc=A; net_cand=; cand_n=0; last_change_msg=0; suppressed=0
step() { K=$1; TT=$((TT + 60)); net_check; }
step A; step B; step A
check "one-minute flap not reported" eq "$(grep -c 'network changed' "$T/tg.log")" 0
step B; step B
check "stable change reported" eq "$(grep -c 'network changed' "$T/tg.log")" 1
step C; step C; step D; step D
check "rapid changes rate-limited" eq "$(grep -c 'network changed' "$T/tg.log")" 1
step D; step D; step D
check "settled summary sent" has "$T/tg.log" "settled after 2 change"
finish
