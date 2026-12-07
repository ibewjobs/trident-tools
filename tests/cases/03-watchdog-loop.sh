# The main loop against a scripted timeline: up, carrier outage, back on a different band
sandbox; tg_on
echo 1700000000 > "$T/clock"
# timeline driven by the fake clock (seconds since start)
cat > "$T/tick" <<'TICK'
t=$(( $(cat "$T/clock") - 1700000000 ))
if   [ $t -lt 400 ];  then echo up > "$T/net";   echo 0 > "$T/modem/mode"
elif [ $t -lt 700 ];  then echo down > "$T/net"
elif [ $t -lt 1500 ]; then echo up > "$T/net";   echo 1 > "$T/modem/mode"
else                       echo up > "$T/net";   echo 0 > "$T/modem/mode"; fi
[ $t -gt 2400 ] && kill $PPID
TICK
timeout 60 dash "$T/bin/wan-watchdog.sh" >/dev/null 2>&1
check "boot report sent"           has "$T/tg.log" "Trident online after boot\|Trident watchdog restarted"
check "outage classified CARRIER"  has "$T/etc/wan-watchdog.log" "FAIL #1 \[CARRIER\]"
check "connection manager restarted at 5 fails" has "$T/etc/wan-watchdog.log" "action: restarting LTE connection manager"
check "modem reset at 16 fails"    has "$T/etc/wan-watchdog.log" "AT+CFUN=1,1 modem reinit"
check "no reboot for a 5-minute outage" hasnt "$T/calls.log" "reboot"
check "back-online message"        has "$T/tg.log" "Trident back online after"
check "back-online lists actions"  has "$T/tg.log" "actions: restarted connection manager; reset modem"
check "back-online shows new mode" has "$T/tg.log" "now: NR5G-NSA"
check "later band change reported" has "$T/tg.log" "was: NR5G-NSA LTE B66"
check "NSA signal marked invalid"  has "$T/tg.log" "not valid in NSA"

# quiet restart after a survey: no start report
cleanup; sandbox; tg_on
mkdir -p "$T/tmp/wan-watchdog.d"; touch "$T/tmp/wan-watchdog.d/quiet-start"
echo 1700000000 > "$T/clock"
printf '[ $(( $(cat "$T/clock") - 1700000000 )) -gt 120 ] && kill $PPID\n' > "$T/tick"
timeout 30 dash "$T/bin/wan-watchdog.sh" >/dev/null 2>&1
check "quiet-start suppresses the start report" eval '! grep -q "Trident" "$T/tg.log" 2>/dev/null'
check "quiet-start flag consumed" eval '[ ! -f "$T/tmp/wan-watchdog.d/quiet-start" ]'
finish
