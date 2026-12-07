# One survey run end to end: A and B tested, carriers under load captured, preset restored
sandbox; tg_on
export WD_PATH="$T/bin/wan-watchdog.sh"
printf '  3 root S /bin/sh /usr/bin/wan-watchdog.sh\n' >> "$T/ps"
echo "SPEEDTEST_SERVER=12345" >> "$T/etc/trident.conf"
printf 'band=A\ncell=\nmode=nsa\n' > "$T/etc/band-preset"
timeout 120 dash "$T/bin/band-survey.sh" --once >/dev/null 2>&1
CSV="$T/etc/band-survey.csv"
check "two results recorded"          eq "$(grep -c ',ok$' "$CSV")" 2
check "A saw n25 + n71 under load"     eval 'grep ",A," "$CSV" | grep -q "n25 + n71,"'
check "B saw n41 under load"           eval 'grep ",B," "$CSV" | grep -q "n41 x2"'
check "B ran with the primary locked"  has "$T/ubus.log" 'QNWLOCK=\\"common/5g\\",101,396970,15,25'
check "B download parsed in Mbps"      eval 'grep ",B," "$CSV" | grep -q ",212.8,6.0,23,"'
check "pinned server used"             has "$T/speedtest.log" "-s 12345"
check "result sent to Telegram"        has "$T/tg.log" "Band survey"
check "watchdog paused and resumed"    eval 'grep -q "wan-watchdog stop" "$T/init.log" && grep -q "wan-watchdog start" "$T/init.log"'
check "watchdog restart kept quiet"    eval '[ -f "$T/tmp/wan-watchdog.d/quiet-start" ]'
check "user's preset restored after"   eq "$(cat "$T/modem/mode")" 1
check "lock released"                  eval '[ ! -d "$T/tmp/band-survey.lock" ]'
out=$(dash "$T/bin/band-survey.sh" --report)
check "report groups A and B"          eval 'echo "$out" | grep -q " A " && echo "$out" | grep -q " B "'
out=$(dash "$T/bin/band-survey.sh" --speedtest)
check "quick speedtest prints a result" eval 'echo "$out" | grep -q "down /"'
finish
