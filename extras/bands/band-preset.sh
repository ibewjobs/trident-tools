#!/bin/sh
#
# band-preset.sh - band preset and SA/NSA mode control for the Trident
#
# Two independent settings:
#
#   Band preset (which SA bands, and whether the primary is locked)
#     A  SA bands SA_NARROW (default 25:71), no lock
#     B  SA bands SA_WIDE (default 25:41:71), primary locked to the current
#        cell, which must be on a SA_NARROW band (e.g. n25). The extra band
#        (n41) can then only join as a download secondary.
#     C  SA bands SA_WIDE, no lock (the extra band may become primary)
#
#   Mode (which network types the modem may use)
#     auto  SA or NSA, modem chooses
#     sa    SA only - no NSA/LTE fallback if SA has trouble
#     nsa   NSA only - LTE anchor carries upload; SA band preset unused
#
#   NSA band list is never changed here.
#
# USAGE
#   sh band-preset.sh A|B|C           set band preset (mode unchanged)
#   sh band-preset.sh mode auto|sa|nsa
#   sh band-preset.sh E               same as "mode nsa" (older name)
#   sh band-preset.sh show            saved settings + what the modem has
#   sh band-preset.sh restore         re-apply saved settings (used by
#                                     band-survey.sh when a run finishes)
#
# Each change waits for the connection. If it isn't back within 2.5 min,
# it falls back to A + auto and says so.
#
# Saved in /etc/band-preset and uci (lte.band.nr5g_band) so an LTE
# restart doesn't undo it. The modem keeps band lists, mode and lock
# across reboots.
#
# Each change makes the modem re-attach: expect a 30-90 s drop.
#

WD_LIB=1 . "${WD_PATH:-/usr/bin/wan-watchdog.sh}" || { echo "needs /usr/bin/wan-watchdog.sh"; exit 1; }

# band lists for presets A (narrow) and B/C (wide); override in /etc/trident.conf
: "${SA_NARROW:=25:71}"
: "${SA_WIDE:=25:41:71}"
PRESET_FILE=/etc/band-preset
LOCK=/tmp/band-survey.lock     # shared with band-survey.sh: one at a time

at_raw() {
	ubus -t 20 call ledeat send "{\"cmd\":\"$1\"}" 2>/dev/null \
		| awk '{ gsub(/\\r\\n|\\n|\\r/, "\n"); gsub(/\\"/, "\""); print }' | tr -d '\r'
}
at_val() {   # value after the last comma of the +QNW... line
	at_raw "$1" | grep '+QNW' | head -1 | sed 's/.*,//'
}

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

pcc_cell() {   # "PCI ARFCN BAND" of an NR primary, or nothing
	at_raw 'AT+QCAINFO' | awk -F, '/"PCC"/ && /NR5G/ {
		b = $4; gsub(/"/, "", b); n = split(b, w, " ")
		pci = (NF <= 5) ? $5 : $6; gsub(/[^0-9]/, "", pci)
		arf = $2; gsub(/[^0-9]/, "", arf)
		print pci, arf, w[n]; exit }'
}

wait_online() {
	local i=0
	while [ "$i" -lt "$1" ]; do
		ping -c 1 -W 2 -q 1.1.1.1 >/dev/null 2>&1 && return 0
		sleep 5; i=$((i + 5))
	done
	return 1
}

# ---------------------------------------------------------------- modem

set_sa_bands() {
	at_raw "AT+QNWPREFCFG=\\\"nr5g_band\\\",$1" >/dev/null
	if [ "$(uci -q get lte.band.nr5g_band)" != "$1" ]; then
		uci -q set lte.band.nr5g_band="$1" && uci -q commit lte
	fi
}
unlock()  { at_raw 'AT+QNWLOCK=\"common/5g\",0' >/dev/null; }
lock_to() { set -- $1; at_raw "AT+QNWLOCK=\\\"common/5g\\\",$1,$2,15,$3" >/dev/null; }

mode_code() { case "$1" in sa) echo 2;; nsa) echo 1;; *) echo 0;; esac; }   # nr5g_disable_mode
set_mode()  { at_raw "AT+QNWPREFCFG=\\\"nr5g_disable_mode\\\",$(mode_code "$1")" >/dev/null; }

program_band() {   # $1 preset, $2 lock cell for B
	case "$1" in
		A) unlock; set_sa_bands "$SA_NARROW" ;;
		B) set_sa_bands "$SA_WIDE"; lock_to "$2" ;;
		C) unlock; set_sa_bands "$SA_WIDE" ;;
	esac
}

# ---------------------------------------------------------------- saved state

S_BAND=A; S_CELL=""; S_MODE=auto
load() {
	[ -f "$PRESET_FILE" ] || return 0
	if grep -q '^band=' "$PRESET_FILE"; then
		S_BAND=$(sed -n 's/^band=//p' "$PRESET_FILE")
		S_CELL=$(sed -n 's/^cell=//p' "$PRESET_FILE")
		S_MODE=$(sed -n 's/^mode=//p' "$PRESET_FILE")
	else   # first-version file: preset letter on line 1, cell on line 2
		S_BAND=$(sed -n 1p "$PRESET_FILE"); S_CELL=$(sed -n 2p "$PRESET_FILE")
		[ "$S_BAND" = E ] && { S_BAND=A; S_MODE=nsa; }
	fi
	case "$S_BAND" in A|B|C) ;; *) S_BAND=A ;; esac
	case "$S_MODE" in auto|sa|nsa) ;; *) S_MODE=auto ;; esac
	[ "$S_BAND" = B ] && [ -z "$S_CELL" ] && S_BAND=A
}
save() { printf 'band=%s\ncell=%s\nmode=%s\n' "$S_BAND" "$S_CELL" "$S_MODE" > "$PRESET_FILE"; }

band_desc() {
	case "$1" in
		A) echo "A - SA $SA_NARROW, no lock" ;;
		B) echo "B - SA $SA_WIDE, primary locked${2:+ to cell $2 (PCI ARFCN band)}" ;;
		C) echo "C - SA $SA_WIDE, no lock" ;;
	esac
}
mode_desc() {
	case "$1" in
		auto) echo "auto - SA or NSA, modem chooses" ;;
		sa)   echo "sa - SA only" ;;
		nsa)  echo "nsa - NSA only" ;;
	esac
}

# ---------------------------------------------------------------- changes

# after programming: wait, fall back to A+auto if needed, save, report
settle() {   # $1 = what changed (for messages), $2 = "was" description
	local note=""
	sleep 10
	if ! wait_online 150; then
		if [ "$S_BAND" != A ] || [ "$S_MODE" != auto ]; then
			log "band preset: $1 did not come online - falling back to A + auto"
			S_BAND=A; S_CELL=""; S_MODE=auto
			program_band A; set_mode auto
			wait_online 150
			note="$1 did not connect within 2.5 min, so I went back to A + auto.${NL}"
		else
			note="Not back online yet; the watchdog will take over.${NL}"
		fi
	fi
	save
	sleep 10
	net_snapshot
	log "band preset: now band $S_BAND mode $S_MODE - $NS_TYPE $NS_UP"
	printf '%sBand: %s\nMode: %s\nwas: %s\nnow: %s\n(secondaries show up under load - /speedtest to see them)\n' \
		"$note" "$(band_desc "$S_BAND" "$S_CELL")" "$(mode_desc "$S_MODE")" "$2" "$(net_block)"
	[ "$S_MODE" = nsa ] && [ "$S_BAND" != A ] && \
		echo "Note: mode is nsa, so band preset $S_BAND has no effect until mode is auto or sa."
	return 0
}

set_band() {
	local p=$1 cell="" before
	load
	if [ "$p" = B ]; then
		cell=$(pcc_cell)
		case ":$SA_NARROW:" in
			*":${cell##* }:"*) [ -n "$cell" ] ;;
			*) false ;;
		esac || {
			net_snapshot
			echo "B needs the modem on SA with its primary on one of $SA_NARROW to lock to; it's on: $NS_TYPE $NS_UP."
			echo "Try /mode sa (or /band A), wait for SA on one of those bands, then /band B."
			return 1
		}
	fi
	net_snapshot; before="$NS_TYPE $NS_UP"
	log "band preset: band $S_BAND -> $p (mode $S_MODE)"
	program_band "$p" "$cell"
	S_BAND=$p; S_CELL=$cell
	settle "band $p" "$before"
}

set_mode_cmd() {
	local m=$1 before
	case "$m" in auto|sa|nsa) ;; *) echo "Unknown mode '$m'. Use auto, sa or nsa."; return 2 ;; esac
	load
	net_snapshot; before="$NS_TYPE $NS_UP"
	log "band preset: mode $S_MODE -> $m (band $S_BAND)"
	set_mode "$m"
	S_MODE=$m
	settle "mode $m" "$before"
}

restore() {
	load
	program_band "$S_BAND" "$S_CELL"
	set_mode "$S_MODE"
	wait_online 150 || { /etc/init.d/lte restart >/dev/null 2>&1; wait_online 180; }
	echo "band $S_BAND, mode $S_MODE"
}

show() {
	local sa nsa mode lk
	load
	sa=$(at_val 'AT+QNWPREFCFG=\"nr5g_band\"')
	nsa=$(at_val 'AT+QNWPREFCFG=\"nsa_nr5g_band\"')
	mode=$(at_val 'AT+QNWPREFCFG=\"nr5g_disable_mode\"')
	lk=$(at_raw 'AT+QNWLOCK=\"common/5g\"' | grep '+QNW' | head -1 | sed 's/.*+QNWLOCK: //; s/"common\/5g",//')
	case "$mode" in 0) mode=auto;; 1) mode=nsa;; 2) mode=sa;; *) mode="?";; esac
	[ "$lk" = 0 ] && lk=none
	net_snapshot
	echo "Band: $(band_desc "$S_BAND" "$S_CELL")
Mode: $(mode_desc "$S_MODE")
modem has: SA bands ${sa:-?} | NSA bands ${nsa:-?} | mode $mode | lock ${lk:-?}
now on: $NS_TYPE, primary $NS_UP

/band A - SA $SA_NARROW, no lock
/band B - SA $SA_WIDE, primary locked to current $SA_NARROW-band cell
/band C - SA $SA_WIDE, no lock
/mode auto - SA or NSA, modem chooses
/mode sa - SA only (no fallback if SA fails)
/mode nsa - NSA only (LTE anchor for upload)"
}

# ---------------------------------------------------------------- main

locked() {
	if ! take_lock; then echo "Busy - a survey run, speedtest or band change is in progress."; exit 1; fi
	trap 'drop_lock' EXIT
	trap 'drop_lock; exit 1' INT TERM
}

case "$1" in
	A|B|C|a|b|c)   locked; set_band "$(echo "$1" | tr 'abc' 'ABC')" ;;
	E|e)           locked; set_mode_cmd nsa ;;
	mode)          locked; set_mode_cmd "$(echo "$2" | tr 'A-Z' 'a-z')" ;;
	show|"")       show ;;
	restore)       restore ;;
	*) echo "Unknown setting '$1'. Use A, B, C, or mode auto|sa|nsa."; exit 2 ;;
esac
