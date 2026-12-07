#!/bin/sh
#
# tg-bot.sh - Telegram command listener for Trident / M16M43-X75
#
# Polls Telegram for messages (outbound only - no ports opened) and
# answers a fixed list of commands. It never runs message text as a
# shell command, and it only answers the configured chat id (TG_CHAT);
# messages from anyone else are ignored and logged.
#
# Needs: /usr/bin/wan-watchdog.sh. Survey/speedtest/band commands also
#        need extras/bands (band-survey.sh, band-preset.sh).
#        TG_TOKEN and TG_CHAT in /etc/trident.conf or /etc/wan-watchdog.tg.
#
# Telegram allows only ONE program to poll a bot. Don't share this bot's
# token with anything else that reads its messages.
#
# INSTALL
#   cp tg-bot.sh /usr/bin/tg-bot.sh && chmod 755 /usr/bin/tg-bot.sh
#   cp tg-bot.init /etc/init.d/tg-bot && chmod 755 /etc/init.d/tg-bot
#   /etc/init.d/tg-bot enable
#   /etc/init.d/tg-bot start
#   Then send /help to the bot.
#
# REMOVE
#   /etc/init.d/tg-bot stop; /etc/init.d/tg-bot disable
#

WD_LIB=1 . "${WD_PATH:-/usr/bin/wan-watchdog.sh}" || exit 1
SURVEY=/usr/bin/band-survey.sh
PRESET=/usr/bin/band-preset.sh
SURVEY_PID=/var/run/band-survey.pid
SURVEY_LOCK=/tmp/band-survey.lock
BOTSTATE=/tmp/tg-bot.d
POLL=50            # long-poll seconds
MAX_AGE=600        # ignore commands older than this (sent while offline)
CONFIRM_SECS=60

mkdir -p "$BOTSTATE"
API="https://api.telegram.org/bot$TG_TOKEN"

if ! tg_ready; then
	log "tg-bot: TG_TOKEN/TG_CHAT not set in $CONF or $TGCONF - idle"
	sleep 3600; exit 0
fi

reply() {   # Telegram's limit is 4096 chars
	tg_post "$(printf '%s' "$1" | head -c 4000)"
}

reply_pre() {   # monospace, so tables line up
	local t
	t=$(printf '%s' "$1" | head -c 3800 | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')
	curl -s -m 20 $TG_CURL_OPTS \
		--data-urlencode "chat_id=$TG_CHAT" \
		--data-urlencode "parse_mode=HTML" \
		--data-urlencode "text=<pre>$t</pre>" \
		"$API/sendMessage" 2>/dev/null | grep -q '"ok":true' || reply "$1"
}

# used by background jobs to post their result
[ "$1" = "--send" ] && { reply "$2"; exit 0; }

blog() { log "tg-bot: $*"; }

at_raw() {
	ubus -t 20 call ledeat send "{\"cmd\":\"$1\"}" 2>/dev/null \
		| awk '{ gsub(/\\r\\n|\\n|\\r/, "\n"); gsub(/\\"/, "\""); print }' | tr -d '\r'
}

survey_running() { [ -f "$SURVEY_PID" ] && kill -0 "$(cat "$SURVEY_PID")" 2>/dev/null; }
job_running() {
	local p
	p=$(cat "$SURVEY_LOCK/pid" 2>/dev/null)
	[ -n "$p" ] && kill -0 "$p" 2>/dev/null
}

detach() {   # run a command fully in the background
	if command -v setsid >/dev/null 2>&1; then
		setsid "$@" >/dev/null 2>&1 </dev/null &
	else
		"$@" >/dev/null 2>&1 </dev/null &
	fi
}

set_commands() {   # fills the "/" menu in Telegram
	curl -s -m 20 $TG_CURL_OPTS "$API/setMyCommands" \
		--data-urlencode 'commands=[
{"command":"status","description":"Bands, signal, uptime, last outage"},
{"command":"speedtest","description":"Speedtest on the current bands"},
{"command":"survey","description":"One A/B band comparison now"},
{"command":"survey_start","description":"Start multi-day survey (optional days)"},
{"command":"survey_stop","description":"Stop survey, restore your band preset"},
{"command":"report","description":"Survey summary table"},
{"command":"band","description":"Show settings, or set band preset A, B, C"},
{"command":"mode","description":"Set SA/NSA: auto, sa, nsa"},
{"command":"log","description":"Last 15 watchdog log lines"},
{"command":"restartlte","description":"Restart the connection (confirm)"},
{"command":"reboot","description":"Reboot the router (confirm)"},
{"command":"help","description":"List commands"}]' >/dev/null 2>&1
}

# ---------------------------------------------------------------- commands

cmd_help() {
	reply "Trident commands
/status - bands, signal, uptime, last outage
/speedtest - speedtest now on the current bands
/survey - one A/B band comparison now (~5 min, connection blips)
/survey_start [days] - start the multi-day survey (default 4 days)
/survey_stop - stop the survey and restore your band preset
/report - survey summary table
/band - show band preset and mode; /band A, B or C to switch
/mode auto|sa|nsa - SA or NSA, SA only, NSA only
/log - last 15 watchdog log lines
/restartlte - restart the connection (asks to confirm)
/reboot - reboot the router (asks to confirm)
/help - this list"
}

cmd_status() {
	local last sv up
	net_snapshot
	latency_sample
	up=$(fmt_dur "$(uptime_secs)")
	last=$(cat "$LOGFILE.0" "$LOGFILE" 2>/dev/null | grep 'RECOVERED' | tail -1 \
		| awk '{ c = ""; if (match($0, /\[[A-Z]+\]/)) c = substr($0, RSTART, RLENGTH); print $1, substr($2, 1, 5), c }')
	if survey_running; then sv="running"; else sv="off"; fi
	job_running && sv="$sv (test in progress)"
	ps | grep -q '[w]an-watchdog.sh' && wd=running || wd=STOPPED
	reply "Trident status
$(net_block)
ping ${LS_RTT}ms, loss ${LS_LOSS}%
up $up | zombies $(zombie_count) | ledeat $(ledeat_status)
watchdog $wd | survey $sv
last outage recovery: ${last:-none in log}"
}

cmd_bands() {
	local b n l
	b=$(at_raw 'AT+QNWPREFCFG=\"nr5g_band\"' | grep '+QNW' | sed 's/.*,//')
	n=$(at_raw 'AT+QNWPREFCFG=\"nsa_nr5g_band\"' | grep '+QNW' | sed 's/.*,//')
	l=$(at_raw 'AT+QNWLOCK=\"common/5g\"' | grep '+QNW' | sed 's/.*+QNWLOCK: //; s/"common\/5g",//')
	[ "$l" = "0" ] && l="none"
	net_snapshot
	reply "Band settings
SA bands:  ${b:-?}
NSA bands: ${n:-?}
cell lock: ${l:-?}
now on: $NS_TYPE, primary $NS_UP"
}

cmd_log() {
	reply_pre "$(tail -15 "$LOGFILE" 2>/dev/null | cut -c6- || echo 'no log')"
}

cmd_speedtest() {
	if job_running; then reply "Busy - a survey run or speedtest is in progress."; return; fi
	reply "Running speedtest (about 1 min)..."
	detach sh -c "r=\$(sh $SURVEY --speedtest 2>&1); sh $0 --send \"Speedtest: \$r\""
}

cmd_survey() {
	if job_running; then reply "Busy - a survey run or speedtest is in progress."; return; fi
	reply "Starting one A/B comparison (3-5 min). The connection will blip during band switches; results follow."
	detach sh "$SURVEY" --once
}

cmd_survey_start() {
	local days=${1:-4}
	case "$days" in ''|*[!0-9]*) reply "Usage: /survey_start [days], e.g. /survey_start 2"; return;; esac
	[ "$days" -lt 1 ] || [ "$days" -gt 14 ] && { reply "Days must be 1-14."; return; }
	if survey_running; then reply "The survey is already running. /survey_stop to end it."; return; fi
	DAYS=$days detach sh "$SURVEY" --loop
	sleep 2
	if survey_running; then
		reply "Survey started for $days day(s), at hours: $(sed -n 's/^HOURS="\([^"]*\)".*/\1/p' "$SURVEY"). Each run reports here."
	else
		reply "Survey failed to start - check /etc/band-survey.log"
	fi
}

cmd_survey_stop() {
	if ! survey_running && ! job_running; then reply "No survey is running."; return; fi
	reply "Stopping survey and restoring your band preset..."
	reply "$(sh "$SURVEY" --stop 2>&1 | tail -3)"
}

cmd_band() {
	if [ -z "$1" ]; then
		reply "$(sh "$PRESET" show 2>&1)"
		return
	fi
	case "$1" in
		[AaBbCc]) ;;
		[Ee]) cmd_mode nsa; return ;;
		*) reply "Unknown band preset '$1'. /band A, B or C - send /band to see what each is."; return ;;
	esac
	preset_run "band preset $(echo "$1" | tr 'abc' 'ABC')" "$1"
}

cmd_mode() {
	local m
	m=$(echo "$1" | tr 'A-Z' 'a-z')
	case "$m" in
		auto|sa|nsa) ;;
		"") reply "$(sh "$PRESET" show 2>&1)"; return ;;
		*) reply "Unknown mode '$1'. /mode auto, sa or nsa."; return ;;
	esac
	preset_run "mode $m" mode "$m"
}

preset_run() {   # $1 = description, rest = band-preset.sh arguments
	local what=$1; shift
	if survey_running; then reply "The survey is running and would override this. /survey_stop first."; return; fi
	if job_running; then reply "Busy - a survey run, speedtest or band change is in progress."; return; fi
	reply "Switching to $what. The connection drops for 30-90 s; I'll report where it lands."
	detach sh -c "r=\$(sh $PRESET $* 2>&1); sh $0 --send \"\$r\""
}

cmd_report() {
	reply_pre "$(sh "$SURVEY" --report 2>&1)"
}

PENDING=""; PENDING_T=0
ask_confirm() {
	PENDING=$1; PENDING_T=$(now)
	reply "$2
Send /confirm within ${CONFIRM_SECS}s to go ahead."
}

ack_offset() {   # tell Telegram we've handled everything up to now
	curl -s -m 15 $TG_CURL_OPTS "$API/getUpdates?offset=$OFFSET&timeout=0" >/dev/null 2>&1
}

cmd_confirm() {
	if [ -z "$PENDING" ] || [ $(( $(now) - PENDING_T )) -gt "$CONFIRM_SECS" ]; then
		PENDING=""; reply "Nothing to confirm (or it expired)."; return
	fi
	case "$PENDING" in
		restartlte)
			PENDING=""
			reply "Restarting LTE. Back in about a minute; the watchdog will report if it isn't."
			blog "restart LTE requested via Telegram"
			lte_restart ;;
		reboot)
			PENDING=""
			reply "Rebooting. Expect the boot report in 2-3 minutes."
			blog "reboot requested via Telegram"
			echo "$(date '+%m-%d %H:%M') requested via Telegram" > "$REBOOTNOTE"
			ack_offset
			sync
			reboot ;;
	esac
}

handle() {   # $1 = text
	local c a
	c=$(echo "$1" | awk '{print tolower($1)}' | sed 's/@.*//')
	a=$(echo "$1" | awk '{print $2}')
	case "$c" in
		/bands|/band|/mode|/speedtest|/survey|/survey_start|/survey_stop|/report)
			if [ ! -f "$SURVEY" ] || [ ! -f "$PRESET" ]; then
				reply "That needs the bands add-on, which isn't installed (install.sh --bands)."
				return
			fi ;;
	esac
	case "$c" in
		/help|/start) cmd_help ;;
		/status)      cmd_status ;;
		/bands)       cmd_band "" ;;
		/log)         cmd_log ;;
		/speedtest)   cmd_speedtest ;;
		/survey)      cmd_survey ;;
		/survey_start) cmd_survey_start "$a" ;;
		/survey_stop) cmd_survey_stop ;;
		/report)      cmd_report ;;
		/band)        cmd_band "$a" ;;
		/mode)        cmd_mode "$a" ;;
		/restartlte)  ask_confirm restartlte "Restart the LTE connection? Internet drops for about a minute." ;;
		/reboot)      ask_confirm reboot "Reboot the router? Everything drops for 2-3 minutes." ;;
		/confirm)     cmd_confirm ;;
		*)            reply "Unknown command. /help lists them." ;;
	esac
}

# ---------------------------------------------------------------- poll loop

OFFSET=$(cat "$BOTSTATE/offset" 2>/dev/null || echo 0)
blog "started"
set_commands

while :; do
	resp=$(curl -s -m $((POLL + 20)) $TG_CURL_OPTS \
		"$API/getUpdates?offset=$OFFSET&timeout=$POLL&allowed_updates=%5B%22message%22%5D" 2>/dev/null)
	case "$resp" in
		*'"ok":true'*) ;;
		*'"error_code":409'*) blog "another program is polling this bot (409) - retry in 5 min"; sleep 300; continue ;;
		*) sleep 30; continue ;;
	esac

	json_init
	json_load "$resp" 2>/dev/null || { sleep 5; continue; }
	json_select result || { sleep 5; continue; }
	json_get_keys keys
	jobs=""
	for k in $keys; do
		json_select "$k"
		json_get_var uid update_id
		text=""; chat=""; date=0
		if json_select message; then
			json_get_var text text
			text=$(echo "$text" | head -1 | tr '\t' ' ')
			json_get_var date date
			json_select chat && { json_get_var chat id; json_select ..; }
			json_select ..
		fi
		json_select ..
		OFFSET=$((uid + 1))
		jobs="$jobs$chat	$date	$text$NL"
	done
	echo "$OFFSET" > "$BOTSTATE/offset"

	# handle after parsing: handlers use jshn too and would clobber it
	# (here-doc, not a pipe, so PENDING survives between polls)
	while IFS='	' read -r chat date text; do
		[ -z "$chat" ] && continue
		if [ "$chat" != "$TG_CHAT" ]; then
			blog "ignored message from chat $chat"
			continue
		fi
		case "$text" in /*) ;; *) continue ;; esac
		# skip stale commands - unless the router clock isn't set yet
		if [ "$(date +%Y)" -ge 2025 ] && [ $(( $(now) - date )) -gt "$MAX_AGE" ]; then
			reply "Skipped \"$text\" - it was sent $(fmt_dur $(( $(now) - date ))) ago while I was offline. Send it again if you still want it."
			continue
		fi
		blog "command: $text"
		handle "$text"
	done <<JOBS
$jobs
JOBS
done
