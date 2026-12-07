#!/bin/sh
#
# wan-watchdog.sh - connectivity watchdog, diagnostic logger and optional
#                   Telegram reporter for Trident / M16M43-X75 class 5G CPEs
#
# Part of trident-tools: https://github.com/ibewjobs/trident-tools
#
# WHAT IT DOES
#   - Tests reachability every INTERVAL seconds in three tiers, so the log
#     records WHICH layer failed rather than just "no internet".
#   - Restarts the LTE connection manager (quectel-CM) if it exits; nothing
#     in stock firmware supervises it.
#   - Escalates on sustained failure: connection manager, then modem
#     reinit, then reboot - but only for faults that are actually local.
#   - Logs one status line an hour: signal, band, carrier count, latency,
#     loss, zombie count, memory. This is what makes a support call
#     diagnosable.
#   - Reaps the ledeat zombie leak by restarting LTE when the count crosses
#     a threshold. Unnecessary once ledeat is patched; harmless if left.
#   - Optionally reports to Telegram (see below). Off unless configured.
#
# THE THREE TIERS
#   T1 carrier   ping the link-local default gateway over the WAN device.
#                Proves radio, PDP context and routing into the core.
#                Carrier DNS servers and transit hops generally drop ICMP
#                echo, so the gateway is the only thing that answers.
#   T2 internet  IPv6 to public anycast. Proves native routing.
#   T3 internet  IPv4 to public anycast. On an IPv6-only carrier this also
#                proves the CLAT/NAT64 path.
#
#   Classification decides what is permitted:
#     CARRIER   T1 fails              -> full escalation
#     CLAT      T1,T2 ok, T3 fails    -> restart connection manager only
#     UPSTREAM  T1 ok, T2 fails       -> log only; nothing local is wrong
#
#   Without the UPSTREAM case a watchdog resets the modem, and eventually
#   reboots the unit, over an outage on the public internet that no local
#   action can fix.
#
# CONFIGURATION
#   Defaults are below. Override any of them in /etc/trident.conf (plain
#   shell assignments, e.g. DIGEST_HOUR=07). See config/trident.conf.example.
#
# LOG SIZE
#   About 140 bytes per hourly line. LOGMAX (128 KB) holds ~5 weeks, plus
#   one rotation: ~256 KB total. Safe to leave running for years.
#
# TELEGRAM (optional)
#   Off unless a bot token and chat id are set, either in /etc/trident.conf
#   or in /etc/wan-watchdog.tg (chmod 600):
#     TG_TOKEN="123456:ABC..."     # from @BotFather
#     TG_CHAT="123456789"          # your chat id, from getUpdates
#   Test:  sh /usr/bin/wan-watchdog.sh --test
#   If the test reports a certificate error (curl exit 60 or 77), add
#     TG_CURL_OPTS="--cacert /etc/ssl/cacert.pem"   with a CA bundle there.
#
#   Messages: boot report (carriers, signal, ledeat status), network change
#   (primary carrier or SA/NSA mode, debounced), back online after an
#   outage (duration, failed layer, actions, before/after), connection
#   manager restarted, zombie reap, sustained weak signal or packet loss
#   and their recovery, a daily digest, and the reason for any reboot.
#   Outage reports are sent on recovery: the router can't reach Telegram
#   while it is down. Unsent messages queue in RAM (max 20).
#
# INSTALL
#   Use install.sh from the repository. By hand:
#     cp wan-watchdog.sh   /usr/bin/wan-watchdog.sh
#     cp wan-watchdog.init /etc/init.d/wan-watchdog
#     chmod 755 /usr/bin/wan-watchdog.sh /etc/init.d/wan-watchdog
#     /etc/init.d/wan-watchdog enable
#     /etc/init.d/wan-watchdog start
#   Verify:  ps | grep '[w]an-watchdog'; tail -5 /etc/wan-watchdog.log
#
#   sh wan-watchdog.sh --test    send a Telegram test message and exit
#
JSHN="${JSHN:-/usr/share/libubox/jshn.sh}"
. "$JSHN"

# ---------------------------------------------------------------- config

LOGFILE=/etc/wan-watchdog.log
LOGMAX=131072
REBOOTSTAMP=/etc/wan-watchdog.lastreboot
REBOOTNOTE=/etc/wan-watchdog.rebootnote
DIGESTSTAMP=/etc/wan-watchdog.digest
TGCONF=/etc/wan-watchdog.tg
STATE=/tmp/wan-watchdog.d
CMSTAMP=$STATE/cm

INTERVAL=15
WAN_IF=rmnet_mhi0.1
WAN_MTU=1464

TARGETS_V6="2606:4700:4700::1111 2001:4860:4860::8888"
TARGETS_V4="1.1.1.1 8.8.8.8 9.9.9.9"

T_RESTART=5
T_CFUN=16
T_REBOOT=32
LOG_EVERY=20
STATUS_EVERY=240
ZOMBIE_MAX=500

REBOOT_INTERVAL=3600
CM_RESTART_INTERVAL=600
BOOT_GRACE=240
ENFORCE_LMONITOR_OFF=auto  # 1/0, or auto = 1 when /etc/lmonitor.disabled exists

# notifications
NETCHECK_EVERY=4          # healthy cycles between carrier checks (~1 min)
CHANGE_MIN_INTERVAL=300   # at most one network-change message per 5 min
ALERT_MIN_OUTAGE=120      # report outages at least this long (seconds)
RSRP_LOW=-108
RSRP_LOW_HOURS=3
LOSS_HIGH=10
LOSS_HIGH_HOURS=2
DIGEST_HOUR=08            # 24h clock, router local time
START_REPORT_MIN=1800     # don't repeat a start report within 30 min

LEDEAT_PATCHED_MD5=f163d4a884da891e1f6ef77abb816c07
LEDEAT_STOCK_MD5=d1801ed80ae24bc0e5b88b1761ca7204

TG_TOKEN=""
TG_CHAT=""
TG_CURL_OPTS=""
CONF=${TRIDENT_CONF:-/etc/trident.conf}
[ -f "$CONF" ] && . "$CONF"
[ -f "$TGCONF" ] && . "$TGCONF"
if [ "$ENFORCE_LMONITOR_OFF" = auto ]; then
	[ -f /etc/lmonitor.disabled ] && ENFORCE_LMONITOR_OFF=1 || ENFORCE_LMONITOR_OFF=0
fi

NL='
'
mkdir -p "$STATE"

# ---------------------------------------------------------------- basics

ts() { date '+%Y-%m-%d %H:%M:%S'; }
now() { date +%s; }
uptime_secs() { cut -d. -f1 /proc/uptime; }

log() {
	if [ -f "$LOGFILE" ]; then
		sz=$(wc -c < "$LOGFILE" 2>/dev/null || echo 0)
		[ "$sz" -gt "$LOGMAX" ] && mv "$LOGFILE" "$LOGFILE.0"
	fi
	echo "$(ts) $*" >> "$LOGFILE"
}

fmt_dur() {   # seconds -> "6m 30s" / "2h 5m" / "3d 4h"
	local s=$1
	if   [ "$s" -ge 86400 ]; then echo "$((s / 86400))d $((s % 86400 / 3600))h"
	elif [ "$s" -ge 3600 ];  then echo "$((s / 3600))h $((s % 3600 / 60))m"
	elif [ "$s" -ge 60 ];    then echo "$((s / 60))m $((s % 60))s"
	else echo "${s}s"
	fi
}

is_int() { case "$1" in ''|-|*[!0-9-]*) return 1;; *) return 0;; esac; }

# ---------------------------------------------------------------- modem

at_send() {
	ubus -t 15 call ledeat send "{\"cmd\":\"$1\"}" 2>/dev/null \
		| tr -d '\r\n' | sed 's/  */ /g'
}

# Loads ledeat's cached state into MS_* globals. Call directly, not in $().
ubus_get() {
	local info
	MS_RSRP=; MS_RSRQ=; MS_SINR=; MS_TYPE=; MS_SIM=; MS_CA=
	info=$(ubus -t 10 call ledeat get 2>/dev/null)
	[ -z "$info" ] && return 1
	json_init
	json_load "$info" 2>/dev/null || return 1
	json_get_var MS_RSRP LTE_RSRP
	json_get_var MS_RSRQ LTE_RSRQ
	json_get_var MS_SINR LTE_SINR
	json_get_var MS_TYPE LTE_TYPE
	json_get_var MS_SIM  LTE_SIM
	json_get_var MS_CA   LTE_CAINFO
	# In NSA, ledeat's RSRQ/SINR fields hold values from another source
	# (seen: RSRQ +6, SINR -11 on a link doing 177 Mbps). Only RSRP holds up.
	case "$MS_TYPE" in *NSA*) MS_RSRQ="?"; MS_SINR="?" ;; esac
	return 0
}

# QCAINFO text on stdin -> three lines: up, down, key.
#   LTE line: "PCC",freq,bw,"LTE BAND 2",state,PCI,rsrp,...
#   NR PCC:   "PCC",freq,bw,"NR5G BAND 41",PCI
#   NR SCC:   "SCC",freq,bw,"NR5G BAND 71",state,PCI,...
ca_parse() {
	tr -d '\r' | awk -F, '
	/"PCC"|"SCC"/ {
		b = $4; gsub(/"/, "", b)
		n = split(b, w, " "); num = w[n]
		nr = (b ~ /^NR/)
		lab = nr ? "n" num : "LTE B" num
		if ($0 ~ /"PCC"/) {
			pci = (nr && NF <= 5) ? $5 : $6
			up  = lab " (PCI " pci ")"
			key = lab "/" $2 "/" pci
		}
		if (!(lab in cnt)) order[++k] = lab
		cnt[lab]++
	}
	END {
		d = ""
		for (i = 1; i <= k; i++) {
			s = order[i]; if (cnt[order[i]] > 1) s = s " x" cnt[order[i]]
			d = (d == "") ? s : d " + " s
		}
		print (up  == "" ? "?" : up)
		print (d   == "" ? "?" : d)
		print (key == "" ? "?" : key)
	}'
}

# Sets NS_TYPE NS_UP NS_DOWN NS_KEY NS_SIG NS_PCC. Call directly, not in $().
net_snapshot() {
	local p
	if ! ubus_get; then
		NS_TYPE="?"; NS_UP="?"; NS_DOWN="?"; NS_KEY="unreachable"; NS_SIG="modem unreachable"; NS_PCC="?"
		return 1
	fi
	p=$(echo "$MS_CA" | ca_parse)
	NS_UP=$(echo "$p" | sed -n 1p)
	NS_DOWN=$(echo "$p" | sed -n 2p)
	NS_TYPE=${MS_TYPE:-?}
	NS_KEY="$NS_TYPE|$(echo "$p" | sed -n 3p)"
	case "$NS_TYPE" in
		# in NSA ledeat fills RSRQ/SINR from another source; only RSRP is trustworthy
		*NSA*) NS_SIG="rsrp ${MS_RSRP:-?} (LTE anchor; rsrq/sinr not valid in NSA)" ;;
		*)     NS_SIG="rsrp ${MS_RSRP:-?} rsrq ${MS_RSRQ:-?} sinr ${MS_SINR:-?}" ;;
	esac
	NS_PCC=$(echo "$NS_UP" | sed 's/ (PCI.*//; s/ /_/g')
	return 0
}

net_block() {   # multi-line carrier description from the last snapshot
	printf '%s\nup:   %s\ndown: %s\n%s' "$NS_TYPE" "$NS_UP" "$NS_DOWN" "$NS_SIG"
}

modem_state() {   # one-line form for the log
	ubus_get || { echo "modem=UNREACHABLE"; return; }
	local band scc
	band=$(echo "$MS_CA" | tr -d '\r' \
		| sed -n 's/.*"PCC",[0-9]*,[0-9]*,"\([^"]*\)".*/\1/p' \
		| awk '{print $1"-"$NF}')
	scc=$(echo "$MS_CA" | grep -c '"SCC"')
	echo "rsrp=${MS_RSRP:-?} rsrq=${MS_RSRQ:-?} sinr=${MS_SINR:-?} type=${MS_TYPE:-?} band=${band:-?} cc=$((scc + 1)) sim=${MS_SIM:-?}"
}

iface_state() {
	local g r
	g=$(ip -6 addr show dev "$WAN_IF" 2>/dev/null | grep -c 'scope global')
	r=$(route -n 2>/dev/null | grep -c 'rmnet_mhi0')
	echo "globaddr=$g routes=$r"
}

proc_state() {
	local cm at
	ps | grep -q '[q]uectel-CM' && cm=up || cm=DOWN
	ps | grep -q '[l]edeat'     && at=up || at=DOWN
	echo "quectel-CM=$cm ledeat=$at"
}

zombie_count() { ps | awk '$4=="Z"' | wc -l; }

ledeat_status() {
	case "$(md5sum /usr/sbin/ledeat 2>/dev/null | cut -d' ' -f1)" in
		"$LEDEAT_PATCHED_MD5") echo "patched" ;;
		"$LEDEAT_STOCK_MD5")   echo "STOCK - zombie fix missing, run apply-trident-fixes.sh" ;;
		*)                     echo "UNKNOWN BUILD - firmware changed? zombie fix needs re-deriving" ;;
	esac
}

# Sets LS_RTT and LS_LOSS. Call directly, not in $().
latency_sample() {
	local out
	out=$(ping -c 5 -W 2 -q 1.1.1.1 2>/dev/null)
	LS_LOSS=$(echo "$out" | sed -n 's/.*, \([0-9]*\)% packet loss.*/\1/p')
	LS_RTT=$(echo "$out" | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/[0-9.]*.*|\1|p')
	LS_RTT=${LS_RTT:-?}; LS_LOSS=${LS_LOSS:-100}
}

# ---------------------------------------------------------------- reachability

wan_gateway() {
	ip -6 route 2>/dev/null | awk '/^default/ && /rmnet_mhi0/ {
		for (i=1; i<=NF; i++) if ($i=="via") { print $(i+1); exit }
	}'
}

t1_carrier() {
	local gw
	gw=$(wan_gateway)
	[ -z "$gw" ] && return 1
	ping -6 -c 1 -W 2 -I "$WAN_IF" "$gw" >/dev/null 2>&1
}

t2_inet6() {
	local t
	for t in $TARGETS_V6; do ping -6 -c 1 -W 2 -q "$t" >/dev/null 2>&1 && return 0; done
	return 1
}

t3_inet4() {
	local t
	for t in $TARGETS_V4; do ping -c 1 -W 2 -q "$t" >/dev/null 2>&1 && return 0; done
	return 1
}

class_rank() { case "$1" in CARRIER) echo 3;; CLAT) echo 2;; UPSTREAM) echo 1;; *) echo 0;; esac; }

class_desc() {
	case "$1" in
		CARRIER)  echo "CARRIER - radio or data session down" ;;
		CLAT)     echo "CLAT - IPv6 fine, IPv4 translation broken" ;;
		UPSTREAM) echo "UPSTREAM - carrier link fine, internet beyond it unreachable" ;;
		*)        echo "$1" ;;
	esac
}

# ---------------------------------------------------------------- actions

stop_lmonitor() {
	[ "$ENFORCE_LMONITOR_OFF" = "1" ] || return 0
	/etc/init.d/lmonitor stop 2>/dev/null
	killall lmonitor 2>/dev/null
}

lte_restart() {
	/etc/init.d/lte restart 2>/dev/null
	sleep 2
	stop_lmonitor
}

assert_mtu() {
	local cur
	[ "$WAN_MTU" = "0" ] && return 0
	cur=$(cat /sys/class/net/$WAN_IF/mtu 2>/dev/null)
	if [ -n "$cur" ] && [ "$cur" != "$WAN_MTU" ]; then
		ip link set "$WAN_IF" mtu "$WAN_MTU" 2>/dev/null && \
			log "MTU on $WAN_IF was $cur, corrected to $WAN_MTU"
	fi
}

# ---------------------------------------------------------------- telegram

tg_ready() { [ -n "$TG_TOKEN" ] && [ -n "$TG_CHAT" ]; }

tg_post() {   # returns 0 if Telegram accepted the message
	local r
	r=$(curl -s -m 20 $TG_CURL_OPTS \
		--data-urlencode "chat_id=$TG_CHAT" \
		--data-urlencode "text=$1" \
		"https://api.telegram.org/bot$TG_TOKEN/sendMessage" 2>/dev/null)
	echo "$r" | grep -q '"ok":true'
}

tg_flush() {
	local f
	for f in "$STATE"/q.*; do
		[ -f "$f" ] || continue
		tg_post "$(cat "$f")" || return 1
		rm -f "$f"
	done
	return 0
}

tg_queue() {
	local seq
	# keep at most 20 queued; drop the oldest
	while [ "$(ls "$STATE"/q.* 2>/dev/null | wc -l)" -ge 20 ]; do
		rm -f "$(ls "$STATE"/q.* | head -1)"
	done
	seq=$(( $(cat "$STATE/qseq" 2>/dev/null || echo 0) + 1 ))
	echo "$seq" > "$STATE/qseq"
	printf '[delayed from %s]\n%s' "$(date '+%m-%d %H:%M')" "$1" > "$STATE/q.$(printf '%06d' "$seq")"
}

# Send now if possible, otherwise queue for later. Only call while online.
tg() {
	tg_ready || return 0
	if tg_flush && tg_post "$1"; then
		return 0
	fi
	tg_queue "$1"
	log "telegram send failed - queued"
	return 1
}

# ---------------------------------------------------------------- reports

start_report() {
	local up hdr last note msg
	# band-survey.sh restarts the watchdog after each run; that restart
	# isn't news
	if [ -f "$STATE/quiet-start" ]; then rm -f "$STATE/quiet-start"; return 0; fi
	tg_ready || return 0
	last=$(cat "$STATE/startrep" 2>/dev/null || echo 0)
	[ $(( $(now) - last )) -lt "$START_REPORT_MIN" ] && return 0
	now > "$STATE/startrep"

	up=$(uptime_secs)
	if [ "$up" -lt 900 ]; then hdr="Trident online after boot (up $(fmt_dur "$up"))"
	else hdr="Trident watchdog restarted (up $(fmt_dur "$up"))"
	fi

	note=""
	if [ -f "$REBOOTNOTE" ]; then
		note="${NL}Rebooted by watchdog: $(cat "$REBOOTNOTE")"
		rm -f "$REBOOTNOTE"
	fi

	msg="$hdr$note${NL}$(net_block)${NL}ledeat: $(ledeat_status) | zombies $(zombie_count)"
	tg "$msg"
}

# Debounced carrier-change detection. Called once a minute while healthy.
net_check() {
	local t
	net_snapshot || return 0
	t=$(now)

	if [ "$NS_KEY" = "$net_last" ]; then
		net_cand=; cand_n=0
	else
		if [ "$NS_KEY" = "$net_cand" ]; then cand_n=$((cand_n + 1))
		else net_cand=$NS_KEY; cand_n=1
		fi
		if [ "$cand_n" -ge 2 ]; then
			log "network change: $net_last_desc -> $NS_TYPE $NS_UP"
			if [ $((t - last_change_msg)) -ge "$CHANGE_MIN_INTERVAL" ]; then
				local extra=""
				[ "$suppressed" -gt 0 ] && extra=" (+$suppressed earlier change(s) not reported)"
				tg "Trident network changed$extra${NL}was: $net_last_desc${NL}now: $(net_block)"
				last_change_msg=$t; suppressed=0
			else
				suppressed=$((suppressed + 1))
			fi
			net_last=$NS_KEY; net_last_desc="$NS_TYPE $NS_UP"
			net_cand=; cand_n=0
		fi
	fi

	# Changes were held back by the rate limit and things have settled:
	# report where it ended up.
	if [ "$suppressed" -gt 0 ] && [ $((t - last_change_msg)) -ge "$CHANGE_MIN_INTERVAL" ]; then
		tg "Trident network settled after $suppressed change(s)${NL}now: $(net_block)"
		last_change_msg=$t; suppressed=0
	fi
}

# Appends one hourly sample to today's file for the digest.
day_sample() {
	echo "S $(now) ${MS_RSRP:-?} ${MS_RSRQ:-?} ${MS_SINR:-?} ${NS_TYPE:-?} ${NS_PCC:-?} ${LS_RTT:-?} ${LS_LOSS:-?}" >> "$STATE/day"
}

digest_text() {
	awk -v up="$1" -v z="$2" -v mem="$3" -v day="$4" '
	function num(v) { return (v ~ /^-?[0-9.]+$/) }
	function d(x) { return (x >= 3600) ? int(x/3600) "h " int(x%3600/60) "m" : (x >= 60) ? int(x/60) "m " (x%60) "s" : x "s" }
	$1 == "S" {
		s++
		if (num($3)) { if (rmin == "" || $3 < rmin) rmin = $3; if (rmax == "" || $3 > rmax) rmax = $3 }
		if (num($5)) { if (smin == "" || $5 < smin) smin = $5; if (smax == "" || $5 > smax) smax = $5 }
		if (num($8)) { n8++; tsum += $8; if (tmin == "" || $8 < tmin) tmin = $8; if (tmax == "" || $8 > tmax) tmax = $8 }
		if (num($9) && $9 > lmax) lmax = $9
		b = $7; gsub(/_/, " ", b); if (!(b in bc)) bo[++nb] = b; bc[b]++
	}
	$1 == "O" { o++; otot += $3; if ($3 > olong) { olong = $3; ocls = $4 } }
	END {
		print "Trident daily - " day
		print "up " up " | zombies " z " | mem " int(mem/1024) "MB"
		if (o) print "outages: " o " (total " d(otot) "), longest " d(olong) " [" ocls "]"
		else   print "outages: none"
		if (s) {
			print "rsrp " rmin ".." rmax "  sinr " smin ".." smax
			if (n8) printf "latency %d-%dms avg %dms, worst loss %d%%\n", tmin, tmax, tsum/n8, lmax
			line = "primary band:"
			for (i = 1; i <= nb; i++) line = line " " bo[i] " " bc[bo[i]] "h" (i < nb ? "," : "")
			print line
		} else print "no hourly samples yet"
	}' "$STATE/day" 2>/dev/null
}

digest_check() {
	local today
	[ "$(date +%H)" = "$DIGEST_HOUR" ] || return 0
	today=$(date +%Y-%m-%d)
	[ "$(cat "$DIGESTSTAMP" 2>/dev/null)" = "$today" ] && return 0
	tg_ready || return 0
	local mem
	mem=$(awk '/MemAvailable/{print $2}' /proc/meminfo 2>/dev/null)
	if tg "$(digest_text "$(fmt_dur "$(uptime_secs)")" "$(zombie_count)" "${mem:-0}" "$today")"; then
		echo "$today" > "$DIGESTSTAMP"
		: > "$STATE/day"
	fi
}

# Hourly status: log line, digest sample, signal and loss alerts.
hourly_status() {
	local z mem np
	net_snapshot
	latency_sample
	z=$(zombie_count)
	mem=$(awk '/MemAvailable/{print $2}' /proc/meminfo 2>/dev/null)
	np=$(ps | wc -l)
	log "status: $(modem_state) rtt=${LS_RTT}ms loss=${LS_LOSS}% | zombies=$z memavail=${mem:-?}kB procs=$np"
	day_sample

	# weak signal, sustained
	if is_int "$MS_RSRP"; then
		if [ "$MS_RSRP" -lt "$RSRP_LOW" ]; then
			low_n=$((low_n + 1))
			if [ "$low_n" -eq "$RSRP_LOW_HOURS" ]; then
				tg "Trident weak signal for ${low_n}h (rsrp below $RSRP_LOW)${NL}$(net_block)"
				low_alert=1
			fi
		else
			[ "$low_alert" = 1 ] && tg "Trident signal recovered${NL}$(net_block)"
			low_n=0; low_alert=0
		fi
	fi

	# packet loss, sustained
	if is_int "$LS_LOSS"; then
		if [ "$LS_LOSS" -ge "$LOSS_HIGH" ]; then
			loss_n=$((loss_n + 1))
			if [ "$loss_n" -eq "$LOSS_HIGH_HOURS" ]; then
				tg "Trident packet loss ${LS_LOSS}% for ${loss_n}h, rtt ${LS_RTT}ms${NL}$(net_block)"
				loss_alert=1
			fi
		else
			[ "$loss_alert" = 1 ] && tg "Trident packet loss cleared (${LS_LOSS}%, rtt ${LS_RTT}ms)"
			loss_n=0; loss_alert=0
		fi
	fi

	if [ "$ZOMBIE_MAX" -gt 0 ] && [ "$z" -ge "$ZOMBIE_MAX" ]; then
		log "  zombie threshold reached - restarting lte to reap (ledeat leak)"
		lte_restart
		sleep 30
		log "  after reap: $(zombie_count) zombies"
		tg "Trident reaped $z zombie processes by restarting LTE.${NL}ledeat: $(ledeat_status)${NL}If this repeats, the zombie patch has been undone."
	fi
}

# ---------------------------------------------------------------- --test

if [ "$1" = "--test" ]; then
	if ! tg_ready; then
		echo "No token/chat id. Set TG_TOKEN and TG_CHAT in $CONF or $TGCONF."
		exit 1
	fi
	net_snapshot
	msg="Trident test message $(ts)${NL}$(net_block)${NL}ledeat: $(ledeat_status) | zombies $(zombie_count)"
	r=$(curl -s -m 20 $TG_CURL_OPTS \
		--data-urlencode "chat_id=$TG_CHAT" \
		--data-urlencode "text=$msg" \
		"https://api.telegram.org/bot$TG_TOKEN/sendMessage" 2>&1); rc=$?
	if echo "$r" | grep -q '"ok":true'; then
		echo "Sent. Check Telegram."
		echo "---"; echo "$msg"
		exit 0
	fi
	echo "FAILED (curl exit $rc)"
	case $rc in
		60|77) echo "Certificate problem: curl has no CA bundle. See TELEGRAM SETUP in this file." ;;
		6)     echo "Could not resolve api.telegram.org - is the connection up?" ;;
		28)    echo "Timed out reaching api.telegram.org." ;;
	esac
	echo "Response: $r"
	exit 1
fi

# ---------------------------------------------------------------- main

[ "${WD_LIB:-0}" = 1 ] && return 0 2>/dev/null

log "watchdog started (interval ${INTERVAL}s, 3-tier, telegram $(tg_ready && echo on || echo off))"

fails=0; iter=0; class=OK
started=0
net_last=; net_last_desc="?"; net_cand=; cand_n=0; last_change_msg=0; suppressed=0
low_n=0; low_alert=0; loss_n=0; loss_alert=0
out_start=0; out_worst=OK; out_actions=; out_before=
cm_restarted=0

while :; do

	if [ "$(uptime_secs)" -lt "$BOOT_GRACE" ]; then
		sleep "$INTERVAL"; continue
	fi

	if [ "$ENFORCE_LMONITOR_OFF" = "1" ] && ps | grep -q '[l]monitor'; then
		log "lmonitor was running again - stopping it"
		stop_lmonitor
	fi

	if ! ps | grep -q '[q]uectel-CM'; then
		t=$(now); last=0
		[ -s "$CMSTAMP" ] && last=$(cat "$CMSTAMP")
		if [ $((t - last)) -ge "$CM_RESTART_INTERVAL" ]; then
			log "quectel-CM NOT RUNNING - restarting lte - $(modem_state) $(iface_state)"
			echo "$t" > "$CMSTAMP"
			cm_restarted=$t
			lte_restart
			sleep 45; continue
		fi
	fi

	if t3_inet4; then
		assert_mtu

		if [ "$started" = 0 ]; then
			net_snapshot && { net_last=$NS_KEY; net_last_desc="$NS_TYPE $NS_UP"; }
			start_report
			started=1
		fi

		if [ "$fails" -gt 0 ]; then
			dur=$(( $(now) - out_start ))
			log "RECOVERED after $fails failed check(s) [$class] - $(modem_state) $(iface_state)"
			echo "O $(now) $dur $out_worst" >> "$STATE/day"
			if [ "$dur" -ge "$ALERT_MIN_OUTAGE" ] || [ -n "$out_actions" ]; then
				net_snapshot
				msg="Trident back online after $(fmt_dur "$dur")${NL}cause: $(class_desc "$out_worst")"
				[ -n "$out_actions" ] && msg="$msg${NL}actions:${out_actions%;}"
				[ "$NS_KEY" != "$out_before" ] && msg="$msg${NL}was: $net_last_desc"
				msg="$msg${NL}now: $(net_block)"
				tg "$msg"
			fi
			net_snapshot && { net_last=$NS_KEY; net_last_desc="$NS_TYPE $NS_UP"; net_cand=; cand_n=0; }
			fails=0; class=OK; out_worst=OK; out_actions=
		fi

		if [ "$cm_restarted" != 0 ]; then
			net_snapshot
			tg "Trident: quectel-CM had stopped and was restarted at $(date -d @$cm_restarted '+%H:%M' 2>/dev/null || echo '?'). Back online.${NL}$(net_block)"
			cm_restarted=0
		fi

		iter=$((iter + 1))
		[ $((iter % NETCHECK_EVERY)) -eq 0 ] && { net_check; digest_check; }
		[ $((iter % STATUS_EVERY)) -eq 0 ] && hourly_status

		sleep "$INTERVAL"; continue
	fi

	# ---- IPv4 is down: classify
	if ! t1_carrier; then class=CARRIER
	elif ! t2_inet6; then class=UPSTREAM
	else class=CLAT
	fi

	fails=$((fails + 1))
	if [ "$fails" -eq 1 ]; then
		out_start=$(now); out_actions=; out_before=$net_last; out_worst=$class
	fi
	[ "$(class_rank "$class")" -gt "$(class_rank "$out_worst")" ] && out_worst=$class

	if [ "$fails" -eq 1 ] || [ $((fails % LOG_EVERY)) -eq 0 ]; then
		log "FAIL #$fails [$class] - $(modem_state) $(iface_state) $(proc_state)"
	fi

	if [ "$class" = "UPSTREAM" ]; then sleep "$INTERVAL"; continue; fi

	if [ "$fails" -eq "$T_RESTART" ]; then
		log "  CEER:    $(at_send 'AT+CEER')"
		log "  COPS:    $(at_send 'AT+COPS?')"
		log "  CGACT:   $(at_send 'AT+CGACT?')"
		log "  CGPADDR: $(at_send 'AT+CGPADDR')"
		log "  action: restarting LTE connection manager [$class]"
		out_actions="$out_actions restarted connection manager;"
		lte_restart
		sleep 45; continue
	fi

	[ "$class" = "CARRIER" ] || { sleep "$INTERVAL"; continue; }

	if [ "$fails" -eq "$T_CFUN" ]; then
		log "  CEER:    $(at_send 'AT+CEER')"
		log "  CGACT:   $(at_send 'AT+CGACT?')"
		log "  action: AT+CFUN=1,1 modem reinit"
		out_actions="$out_actions reset modem;"
		at_send 'AT+CFUN=1,1' >/dev/null
		sleep 60
		lte_restart
		sleep 45; continue

	elif [ "$fails" -ge "$T_REBOOT" ]; then
		t=$(now); last=0
		[ -s "$REBOOTSTAMP" ] && last=$(cat "$REBOOTSTAMP")
		if [ $((t - last)) -ge "$REBOOT_INTERVAL" ]; then
			log "  CEER:  $(at_send 'AT+CEER')"
			log "  action: REBOOT (last resort)"
			echo "$(date '+%m-%d %H:%M') after $(fmt_dur $((t - out_start))) down [$out_worst];$out_actions rebooted" > "$REBOOTNOTE"
			echo "$t" > "$REBOOTSTAMP"
			sync
			reboot
			sleep 120
		else
			[ $((fails % LOG_EVERY)) -eq 0 ] && \
				log "  reboot suppressed (last reboot $((t - last))s ago)"
		fi
	fi

	sleep "$INTERVAL"
done
