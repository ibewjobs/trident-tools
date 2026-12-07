#!/bin/sh
#
# band-survey.sh - compare SA band configurations by real speedtests
#                  at different times of day (Trident / M16M43-X75)
#
# Each run tests two configurations back to back, alternating which goes
# first so neither always gets the quieter slot:
#
#   A  nr5g_band SA_NARROW (default 25:71)
#   B  nr5g_band SA_WIDE (25:41:71), with the primary carrier locked to the
#                            cell A was using, so n41 can only join as a
#                            download secondary and upload stays on
#                            n25/n71
#
# For each test it records the carriers seen DURING the speedtest
# (secondaries only appear under load), RSRP/RSRQ/SINR, down/up/ping.
# Afterwards it ALWAYS puts back your /band preset (A if none was set),
# even if interrupted.
#
# Needs /usr/bin/wan-watchdog.sh (borrows its helpers). The watchdog
# is paused during each run so it doesn't mistake a band switch for an
# outage, and restarted after.
#
# USAGE
#   sh /usr/bin/band-survey.sh --once      one run now (about 3-5 min)
#   sh /usr/bin/band-survey.sh --report    summary table by time of day
#   sh /usr/bin/band-survey.sh --loop      run at each hour in HOURS, for
#                                          DAYS days, then stop. Start it
#                                          detached so it survives logout:
#     nohup sh /usr/bin/band-survey.sh --loop >/dev/null 2>&1 &
#   sh /usr/bin/band-survey.sh --stop      stop a running loop, restore your /band preset
#   sh /usr/bin/band-survey.sh --speedtest one speedtest on the current setup,
#                                          no band switching
#
# All of these can also be run from Telegram via tg-bot.sh.
#
# Results: /etc/band-survey.csv (about 2 KB/day). Each result is also
# sent to Telegram if Telegram is configured.
#
# Settings below can be overridden in /etc/trident.conf.
#
# Data: each speedtest moves a few hundred MB at these speeds; 5 runs a
# day x 2 tests is a few GB/day. Fine on unlimited, worth knowing.
#
# The router's CPU may cap a speedtest below the true radio speed. That
# affects A and B equally, so the comparison holds; your PC speedtests
# remain the measure of absolute peak.
#

WD_LIB=1 . "${WD_PATH:-/usr/bin/wan-watchdog.sh}" || { echo "needs /usr/bin/wan-watchdog.sh"; exit 1; }

# defaults; /etc/trident.conf (already loaded above) takes precedence
: "${SURVEY_HOURS:=07 12 17 20 23}"  # local hours to run in --loop
: "${SURVEY_DAYS:=4}"                # DAYS=2 sh band-survey.sh --loop also works
: "${SPEEDTEST_SERVER:=}"            # speedtest server id; "" = auto. Pinning one
                                     # nearby server makes runs comparable.
: "${SA_NARROW:=25:71}"              # config A
: "${SA_WIDE:=25:41:71}"             # config B
: "${SURVEY_LOCK_B:=1}"              # 1 = lock the primary cell during B
HOURS=$SURVEY_HOURS
DAYS=${DAYS:-$SURVEY_DAYS}
SERVER=$SPEEDTEST_SERVER
CFG_A=$SA_NARROW
CFG_B=$SA_WIDE
LOCK_B=$SURVEY_LOCK_B
CSV=/etc/band-survey.csv
SLOG=/etc/band-survey.log
PIDFILE=/var/run/band-survey.pid
STATEDIR=/tmp/band-survey.d
LOCK=/tmp/band-survey.lock
mkdir -p "$STATEDIR"

# only one survey run or speedtest at a time
take_lock() {
	local p
	mkdir "$LOCK" 2>/dev/null && { echo $$ > "$LOCK/pid"; return 0; }
	p=$(cat "$LOCK/pid" 2>/dev/null)
	[ -n "$p" ] && kill -0 "$p" 2>/dev/null && return 1
	rm -rf "$LOCK"
	mkdir "$LOCK" 2>/dev/null && { echo $$ > "$LOCK/pid"; return 0; }
	return 1
}
drop_lock() { [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ] && rm -rf "$LOCK"; }

slog() { echo "$(ts) $*" >> "$SLOG"; [ -t 1 ] && echo "$*"; }

# raw AT response with line breaks kept
at_raw() {
	ubus -t 20 call ledeat send "{\"cmd\":\"$1\"}" 2>/dev/null \
		| awk '{ gsub(/\\r\\n|\\n|\\r/, "\n"); gsub(/\\"/, "\""); print }' | tr -d '\r'
}

# current carriers as "pcc-line" for locking: prints "PCI ARFCN BAND" or nothing
pcc_cell() {
	at_raw 'AT+QCAINFO' | awk -F, '/"PCC"/ && /NR5G/ {
		b = $4; gsub(/"/, "", b); n = split(b, w, " ")
		pci = (NF <= 5) ? $5 : $6; gsub(/[^0-9]/, "", pci)
		arf = $2; gsub(/[^0-9]/, "", arf)
		print pci, arf, w[n]; exit }'
}

carriers_now() {   # "n25 + n71 + n41 x2" style, from a live query
	local d
	d=$(at_raw 'AT+QCAINFO' | ca_parse | sed -n 2p)
	[ "$d" = "?" ] && { ubus_get; d=$(echo "$MS_CA" | ca_parse | sed -n 2p); }
	echo "$d"
}

cc_count() { echo "$1" | awk -F' \\+ ' '{ n = 0; for (i = 1; i <= NF; i++) { n++; if ($i ~ / x[0-9]+$/) { m = $i; sub(/.* x/, "", m); n += m - 1 } } print n }'; }

wait_online() {   # up to $1 seconds
	local i=0
	while [ "$i" -lt "$1" ]; do
		ping -c 1 -W 2 -q 1.1.1.1 >/dev/null 2>&1 && return 0
		sleep 5; i=$((i + 5))
	done
	return 1
}

set_bands() { at_raw "AT+QNWPREFCFG=\\\"nr5g_band\\\",$1" >/dev/null; }
lock_cell() { at_raw "AT+QNWLOCK=\\\"common/5g\\\",$1,$2,15,$3" >/dev/null; }
unlock_cell() { at_raw 'AT+QNWLOCK=\"common/5g\",0' >/dev/null; }
set_mode() { at_raw "AT+QNWPREFCFG=\\\"nr5g_disable_mode\\\",$1" >/dev/null; }

# A for testing: SA 25:71, no lock, SA or NSA allowed
restore_a() {
	unlock_cell
	set_bands "$CFG_A"
	set_mode 0
	if ! wait_online 120; then
		slog "not online 120s after restoring A - restarting lte"
		/etc/init.d/lte restart >/dev/null 2>&1
		wait_online 180
	fi
}

wd_paused=0
pause_watchdog() {
	if ps | grep -q '[w]an-watchdog.sh'; then
		/etc/init.d/wan-watchdog stop >/dev/null 2>&1
		wd_paused=1
	fi
}
resume_watchdog() {
	if [ "$wd_paused" = 1 ]; then
		touch "$STATE/quiet-start"   # no "watchdog restarted" message
		/etc/init.d/wan-watchdog start >/dev/null 2>&1
	fi
	wd_paused=0
}

# put back whatever /band preset the user chose (A if none)
restore_user() {
	if [ -f /usr/bin/band-preset.sh ]; then
		slog "restored $(sh /usr/bin/band-preset.sh restore 2>/dev/null)"
	else
		slog "restoring config A"
		restore_a
	fi
}

cleanup() {
	trap '' INT TERM
	restore_user
	resume_watchdog
	drop_lock
	trap - INT TERM
}

# ---------------------------------------------------------------- speedtest

ST_KIND=""
detect_speedtest() {
	command -v speedtest >/dev/null 2>&1 || { echo "speedtest not found"; return 1; }
	case "$(speedtest --version 2>&1 | head -2)" in
		*Ookla*) ST_KIND=ookla ;;
		*speedtest-cli*|*Python*|*python*) ST_KIND=python ;;
		*) ST_KIND=ookla ;;
	esac
}

run_speedtest() {   # writes JSON to $1
	if [ "$ST_KIND" = ookla ]; then
		speedtest --accept-license --accept-gdpr -f json -p no ${SERVER:+-s $SERVER} > "$1" 2>/dev/null
	else
		speedtest --json --secure ${SERVER:+--server $SERVER} > "$1" 2>/dev/null
	fi
}

# sets R_DOWN R_UP R_PING (Mbps, Mbps, ms) R_SRV
parse_speedtest() {
	local dn up pg srv
	R_DOWN=; R_UP=; R_PING=; R_SRV=
	[ -s "$1" ] || return 1
	json_init
	json_load "$(cat "$1")" 2>/dev/null || return 1
	if [ "$ST_KIND" = ookla ]; then
		json_select download && { json_get_var dn bandwidth; json_select ..; }
		json_select upload   && { json_get_var up bandwidth; json_select ..; }
		json_select ping     && { json_get_var pg latency;   json_select ..; }
		json_select server   && { json_get_var srv name;     json_select ..; }
		R_DOWN=$(awk -v v="$dn" 'BEGIN{ printf "%.1f", v * 8 / 1e6 }')
		R_UP=$(awk -v v="$up" 'BEGIN{ printf "%.1f", v * 8 / 1e6 }')
	else
		json_get_var dn download
		json_get_var up upload
		json_get_var pg ping
		json_select server && { json_get_var srv name; json_select ..; }
		R_DOWN=$(awk -v v="$dn" 'BEGIN{ printf "%.1f", v / 1e6 }')
		R_UP=$(awk -v v="$up" 'BEGIN{ printf "%.1f", v / 1e6 }')
	fi
	R_PING=$(awk -v v="$pg" 'BEGIN{ printf "%.0f", v }')
	R_SRV=$(echo "$srv" | tr ',' ' ')
	[ -n "$dn" ]
}

# ---------------------------------------------------------------- one test

# test_config NAME  -> appends a CSV row, sets T_LINE for the report
test_config() {
	local name=$1 out=$STATEDIR/st.json pid best bestn c n i status
	net_snapshot
	local pre_sig="$MS_RSRP,$MS_RSRQ,$MS_SINR" pre_type=$NS_TYPE pcc=$NS_PCC

	rm -f "$out"
	run_speedtest "$out" &
	pid=$!
	best=""; bestn=0; i=0
	# sample carriers every 3 s while the test runs (max ~90 s)
	while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 30 ]; do
		sleep 3; i=$((i + 1))
		c=$(carriers_now); n=$(cc_count "$c")
		[ "$n" -gt "$bestn" ] && { best=$c; bestn=$n; }
	done
	wait "$pid" 2>/dev/null

	if parse_speedtest "$out"; then status=ok
	else status=FAIL; R_DOWN=; R_UP=; R_PING=; R_SRV=
	fi

	[ -f "$CSV" ] || echo "date,time,config,mode,pcc,carriers_under_load,rsrp,rsrq,sinr,down_mbps,up_mbps,ping_ms,server,status" > "$CSV"
	echo "$(date +%Y-%m-%d),$(date +%H:%M),$name,$pre_type,$pcc,${best:-?},$pre_sig,$R_DOWN,$R_UP,$R_PING,$R_SRV,$status" >> "$CSV"
	T_LINE="$name: ${R_DOWN:-?} down / ${R_UP:-?} up, ${R_PING:-?} ms | ${best:-?}"
	slog "  $T_LINE ($status)"
}

apply_b() {   # $1 = "PCI ARFCN BAND" of A's primary, or empty
	set_bands "$CFG_B"
	if [ "$LOCK_B" = 1 ] && [ -n "$1" ]; then
		set -- $1
		lock_cell "$1" "$2" "$3"
	fi
	wait_online 150
}

one_run() {
	local cell first res_a res_b ok=1
	detect_speedtest || return 1
	take_lock || { slog "another survey run or speedtest is in progress - skipped"; return 1; }
	pause_watchdog
	trap 'cleanup; exit 1' INT TERM

	slog "survey run ($ST_KIND)"
	# make sure we start from A and know A's primary cell
	restore_a; sleep 15
	cell=$(pcc_cell)
	slog "  A primary cell: ${cell:-unknown}"
	[ "$LOCK_B" = 1 ] && [ -z "$cell" ] && slog "  (no NR primary found - B will run unlocked)"

	# alternate order by run count
	runs=$(cat "$STATEDIR/runs" 2>/dev/null || echo 0)
	echo $((runs + 1)) > "$STATEDIR/runs"

	if [ $((runs % 2)) -eq 0 ]; then
		test_config A; res_a=$T_LINE
		if apply_b "$cell"; then sleep 20; test_config B; res_b=$T_LINE
		else slog "  B: did not come online"; res_b="B: did not come online"; fi
	else
		if apply_b "$cell"; then sleep 20; test_config B; res_b=$T_LINE
		else slog "  B: did not come online"; res_b="B: did not come online"; fi
		restore_a; sleep 20
		test_config A; res_a=$T_LINE
	fi

	trap - INT TERM
	cleanup
	tg "Band survey $(date '+%m-%d %H:%M')${NL}$res_a${NL}$res_b"
}

# ---------------------------------------------------------------- report

report() {
	[ -f "$CSV" ] || { echo "no results yet ($CSV)"; return; }
	awk -F, 'NR > 1 && $14 == "ok" {
		h = substr($2, 1, 2) + 0
		slot = (h < 6) ? "1 night 00-06" : (h < 11) ? "2 morning 06-11" : (h < 16) ? "3 midday 11-16" : (h < 21) ? "4 evening 16-21" : "5 late 21-24"
		k = slot SUBSEP $3
		n[k]++; d[k] += $10; u[k] += $11; p[k] += $12
		if (!(k in dmin) || $10 < dmin[k]) dmin[k] = $10
		if (!(k in dmax) || $10 > dmax[k]) dmax[k] = $10
		if ($6 ~ /n41/) n41[k]++
		slots[slot] = 1
	}
	END {
		printf "%-16s %-3s %3s %16s %8s %6s %5s\n", "time of day", "cfg", "n", "down avg (range)", "up avg", "ping", "n41"
		ns = 0; for (s in slots) list[++ns] = s
		for (i = 1; i <= ns; i++) for (j = i + 1; j <= ns; j++) if (list[j] < list[i]) { t = list[i]; list[i] = list[j]; list[j] = t }
		for (i = 1; i <= ns; i++) {
			s = list[i]
			for (c = 1; c <= 2; c++) {
				cfg = (c == 1) ? "A" : "B"; k = s SUBSEP cfg
				if (!(k in n)) continue
				printf "%-16s %-3s %3d %6.0f (%3.0f-%3.0f) %8.1f %6.0f %4d/%d\n", substr(s, 3), cfg, n[k], d[k]/n[k], dmin[k], dmax[k], u[k]/n[k], p[k]/n[k], n41[k], n[k]
			}
		}
		print ""
		print "A = 25:71   B = 25:41:71 with primary locked"
		print "n41 column: tests where n41 actually joined under load"
	}' "$CSV"
	fails=$(awk -F, 'NR > 1 && $14 != "ok"' "$CSV" | wc -l)
	[ "$fails" -gt 0 ] && echo "($fails failed test(s) not counted)"
}

# ---------------------------------------------------------------- loop

loop() {
	local end last=""
	if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
		echo "survey loop already running"; return 1
	fi
	echo $$ > "$PIDFILE"
	end=$(( $(date +%s) + DAYS * 86400 ))
	slog "loop started: hours $HOURS for $DAYS days"
	while [ "$(date +%s)" -lt "$end" ]; do
		h=$(date +%H); stamp=$(date +%Y%m%d)$h
		case " $HOURS " in
			*" $h "*) [ "$stamp" != "$last" ] && { last=$stamp; one_run; } ;;
		esac
		sleep 60
	done
	slog "loop finished"
	tg "Band survey finished ($DAYS days). Run: sh /usr/bin/band-survey.sh --report"
	rm -f "$PIDFILE"
}

quick_speedtest() {   # current setup, no switching; prints one line
	detect_speedtest || return 1
	take_lock || { echo "busy - a survey run or speedtest is already in progress"; return 1; }
	trap 'drop_lock; exit 1' INT TERM
	test_config now >/dev/null 2>&1
	drop_lock; trap - INT TERM
	echo "$T_LINE" | sed 's/^now: //'
}

case "$1" in
	--once)   one_run ;;
	--speedtest) quick_speedtest ;;
	--report) report ;;
	--loop)   loop ;;
	--stop)
		if [ -f "$PIDFILE" ]; then kill "$(cat "$PIDFILE")" 2>/dev/null; rm -f "$PIDFILE"; fi
		killall speedtest 2>/dev/null
		restore_user
		ps | grep -q '[w]an-watchdog.sh' || { touch "$STATE/quiet-start"; /etc/init.d/wan-watchdog start >/dev/null 2>&1; }
		echo "stopped; your band preset and mode restored, watchdog running" ;;
	*) sed -n '2,40p' "$0" ;;
esac
