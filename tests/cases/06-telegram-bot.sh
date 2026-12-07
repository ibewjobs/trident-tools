# The command bot: who it answers, stale commands, confirmations, add-on commands
sandbox; tg_on
export WD_PATH="$T/bin/wan-watchdog.sh"
NOW=$(date +%s)
msg() { printf '{"update_id":%s,"message":{"date":%s,"chat":{"id":%s},"text":"%s"}}' "$1" "${3:-$NOW}" "${4:-1001}" "$2"; }
batch() { printf '{"ok":true,"result":[%s]}\n' "$1" > "$T/updates/$2"; }
run_bot() {   # feed the queued updates, wait until they're consumed and jobs finish
	rm -f "$T/drained"
	dash "$T/bin/tg-bot.sh" >/dev/null 2>&1 &
	bp=$!; i=0
	while [ ! -f "$T/drained" ] && [ $i -lt 200 ]; do /bin/sleep 0.2; i=$((i + 1)); done
	/bin/sleep "${1:-1}"
	kill $bp 2>/dev/null; wait $bp 2>/dev/null
}

batch "$(msg 1 /help),$(msg 2 /status@TridentBot),$(msg 3 hello),$(msg 4 /bogus)" 01
batch "$(msg 5 /help 0 999)" 02
batch "$(msg 6 /reboot $((NOW - 3600)))" 03
batch "$(msg 7 /confirm)" 04
batch "$(msg 8 /reboot),$(msg 9 /confirm)" 05
batch "$(msg 10 /band),$(msg 11 '/mode sa')" 06
run_bot 4
L="$T/tg.log"
check "/help lists commands"           has "$L" "/survey_start \[days\]"
check "/status@botname understood"     has "$L" "Trident status"
check "plain text ignored"             eval '! grep -q hello "$L"'
check "unknown command answered"       has "$L" "Unknown command"
check "stranger's chat ignored"        has "$T/etc/wan-watchdog.log" "ignored message from chat 999"
check "stranger gets no reply"         eq "$(grep -c 'Trident commands' "$L")" 1
check "stale command skipped"          has "$L" 'Skipped "/reboot"'
check "unprompted /confirm refused"    has "$L" "Nothing to confirm"
check "/reboot asks first"             has "$L" "Send /confirm within"
check "confirmed reboot happens"       has "$T/calls.log" "reboot"
check "updates acknowledged before reboot" has "$L" "ACK .*getUpdates?offset="
check "reboot reason saved for boot report" has "$T/etc/wan-watchdog.rebootnote" "requested via Telegram"
check "/band shows settings"           has "$L" "Band: A"
check "/mode sa switched the modem"    eq "$(cat "$T/modem/mode")" 2
check "/mode result reported"          has "$L" "Mode: sa - SA only"

# without the bands add-on, band commands say so
cleanup; sandbox; tg_on
export WD_PATH="$T/bin/wan-watchdog.sh"
rm -f "$T/bin/band-preset.sh" "$T/bin/band-survey.sh"
batch "$(msg 1 /speedtest)" 01
run_bot 1
check "add-on missing is explained"    has "$T/tg.log" "needs the bands add-on"
finish
