#!/bin/sh
#
# apply-trident-fixes.sh - restore all local fixes on a Trident M16M43-X75
#
# Run this after a firmware update, or on a fresh unit. It is idempotent:
# anything already applied is left alone, so it is safe to run repeatedly.
#
#   sh apply-trident-fixes.sh           apply everything, report each step
#   sh apply-trident-fixes.sh --check   report status only, change nothing
#
# Normally run by install.sh. Files next to it are installed too:
#   wan-watchdog.sh  wan-watchdog.init  (and ledeat.patched, if you have
#   one - the repository does not ship the binary; step 1 patches the
#   stock file in place)
#
# WHAT IT DOES
#   1. /usr/sbin/ledeat - 4-byte patch: sigaction(SIGCHLD, SIG_IGN) so the
#      hotplug children it forks are reaped. Without it, zombies fill the
#      process table in ~12 days and the unit stops forking.
#      Only patches the exact build it was analysed on (MD5 checked).
#   2. /etc/init.d/lte stop() - SIGTERM before SIGKILL, so quectel-CM can
#      tear down its session instead of leaving an orphaned PDP context.
#   3. /etc/init.d/lte - comments out "/etc/init.d/lmonitor start".
#   4. /etc/init.d/lmonitor - start_service() returns early when
#      /etc/lmonitor.disabled exists. Blocks all three callers (hotplug
#      inet/10-lte, hotplug lte/00-signal, lte-set.sh) at one point.
#   5. lmonitor disabled at boot and stopped.
#   6. uci: WAN MTU 1464 (QMAP adds 8 bytes; 1472 frames get dropped).
#   7. Watchdog installed and started, if its files are alongside.
#   8. SITE-SPECIFIC: NR band lists. Off unless APPLY_BANDS=1 in
#      /etc/trident.conf.
#
# Every file it changes is first backed up to <file>.orig, but only if no
# .orig exists yet - so the first backup, the true stock file, is kept.
#

# ---------------------------------------------------------------- config

# NR band restriction, measured for one specific location. Leave 0 on any
# other unit. n41 is TDD; at the original site its uplink collapsed to
# 0.39 Mbps with 28% loss. SA excludes it so it cannot become the primary
# carrier; NSA allows it because there the uplink rides the LTE anchor.
# Set APPLY_BANDS=1, SA_BANDS and NSA_BANDS in /etc/trident.conf to use it.
APPLY_BANDS=0
SA_BANDS=""
NSA_BANDS=""

WAN_MTU=1464

LEDEAT_STOCK_MD5="d1801ed80ae24bc0e5b88b1761ca7204"
LEDEAT_PATCHED_MD5="f163d4a884da891e1f6ef77abb816c07"

# ROOT is for testing against a copy of the filesystem. Leave empty on the
# router. When set, uci/ubus/service calls are skipped.
ROOT="${ROOT:-}"

CONF="${TRIDENT_CONF:-$ROOT/etc/trident.conf}"
[ -f "$CONF" ] && . "$CONF"
: "${SA_BANDS:=${SA_NARROW:-25:71}}"
: "${NSA_BANDS:=25:41:71}"

# ---------------------------------------------------------------- setup

CHECK=0
[ "$1" = "--check" ] && CHECK=1

HERE=$(cd "$(dirname "$0")" && pwd)
WORK="$ROOT/tmp/trident-fix.$$"
LTE="$ROOT/etc/init.d/lte"
LMON="$ROOT/etc/init.d/lmonitor"
LEDEAT="$ROOT/usr/sbin/ledeat"

PASS=0; FAIL=0; CHANGED=0; NEED_LTE_RESTART=0

ok()   { echo "  [ OK ] $*"; PASS=$((PASS + 1)); }
done_() { echo "  [DONE] $*"; PASS=$((PASS + 1)); CHANGED=$((CHANGED + 1)); }
todo() { echo "  [TODO] $*"; }
bad()  { echo "  [FAIL] $*"; FAIL=$((FAIL + 1)); }

live() { [ -z "$ROOT" ]; }

backup() {
	[ -f "$1.orig" ] || cp -p "$1" "$1.orig"
}

md5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }

mkdir -p "$WORK"
trap 'rm -rf "$WORK"' EXIT

[ "$CHECK" = 1 ] && echo "CHECK MODE - nothing will be changed" && echo

# ---------------------------------------------------------------- 1 ledeat

echo "1. ledeat zombie fix"
if [ ! -f "$LEDEAT" ]; then
	bad "$LEDEAT not found"
else
	cur=$(md5 "$LEDEAT")
	if [ "$cur" = "$LEDEAT_PATCHED_MD5" ]; then
		ok "already patched"
	elif [ "$cur" != "$LEDEAT_STOCK_MD5" ]; then
		bad "unknown build (md5 $cur) - NOT patching"
		echo "         This firmware differs from the analysed one. The offsets"
		echo "         must be re-derived; patching blindly could break ledeat."
	elif [ "$CHECK" = 1 ]; then
		todo "stock build, needs patch"
	else
		# Prefer a supplied pre-patched binary; otherwise patch a copy here.
		if [ -f "$HERE/ledeat.patched" ] && \
		   [ "$(md5 "$HERE/ledeat.patched")" = "$LEDEAT_PATCHED_MD5" ]; then
			cp "$HERE/ledeat.patched" "$WORK/ledeat"
		else
			cp "$LEDEAT" "$WORK/ledeat"
			# 0x177c (6012): mov r0,#0xf  -> mov r0,#0x11  (SIGTERM -> SIGCHLD)
			printf '\021\000\240\343' | dd of="$WORK/ledeat" bs=1 seek=6012 conv=notrunc 2>/dev/null
			# 0x1780 (6016): add r3,pc,r3 -> mov r3,#1     (handler -> SIG_IGN)
			printf '\001\060\240\343' | dd of="$WORK/ledeat" bs=1 seek=6016 conv=notrunc 2>/dev/null
		fi
		if [ "$(md5 "$WORK/ledeat")" != "$LEDEAT_PATCHED_MD5" ]; then
			bad "patched copy failed verification - original untouched"
		else
			backup "$LEDEAT"
			chmod 755 "$WORK/ledeat"
			# Copy beside it, then rename over: rename works on a running
			# binary, where writing into it would fail with "text file busy".
			cp "$WORK/ledeat" "$LEDEAT.new" && mv "$LEDEAT.new" "$LEDEAT"
			if [ "$(md5 "$LEDEAT")" = "$LEDEAT_PATCHED_MD5" ]; then
				done_ "patched (takes effect on LTE restart)"
				NEED_LTE_RESTART=1
			else
				bad "install did not verify"
			fi
		fi
	fi
fi

# ---------------------------------------------------------------- 2 lte stop()

echo "2. /etc/init.d/lte stop(): SIGTERM before SIGKILL"
if [ ! -f "$LTE" ]; then
	bad "$LTE not found"
elif grep -q '^[[:space:]]*killall ledeat 2>/dev/null' "$LTE"; then
	ok "already applied"
elif [ "$CHECK" = 1 ]; then
	todo "needs applying"
elif ! grep -q '^stop()' "$LTE"; then
	bad "no stop() function found - layout differs, not touching it"
else
	backup "$LTE"
	awk -v body='stop() {\n\tkillall ledeat 2>/dev/null\n\tkillall quectel-CM 2>/dev/null\n\tsleep 2\n\tkillall -9 ledeat 2>/dev/null\n\tkillall -9 quectel-CM 2>/dev/null\n\tsleep 1\n}' '
		/^stop\(\)/ { print body; skip = 1; next }
		skip && /^}/ { skip = 0; next }
		!skip { print }
	' "$LTE" > "$WORK/lte" && sh -n "$WORK/lte" && cp "$WORK/lte" "$LTE"
	if grep -q '^[[:space:]]*killall ledeat 2>/dev/null' "$LTE" && sh -n "$LTE"; then
		done_ "applied"
	else
		bad "edit failed - restore with: cp $LTE.orig $LTE"
	fi
fi

# ---------------------------------------------------------------- 3 lte lmonitor start

echo "3. /etc/init.d/lte: stop it restarting lmonitor"
if [ ! -f "$LTE" ]; then
	bad "$LTE not found"
elif ! grep -q '^[[:space:]]*/etc/init\.d/lmonitor start' "$LTE"; then
	ok "already applied"
elif [ "$CHECK" = 1 ]; then
	todo "needs applying"
else
	backup "$LTE"
	sed 's|^\([[:space:]]*\)/etc/init\.d/lmonitor start|#\1/etc/init.d/lmonitor start|' "$LTE" > "$WORK/lte2" \
		&& sh -n "$WORK/lte2" && cp "$WORK/lte2" "$LTE"
	if ! grep -q '^[[:space:]]*/etc/init\.d/lmonitor start' "$LTE" && sh -n "$LTE"; then
		done_ "applied"
	else
		bad "edit failed - restore with: cp $LTE.orig $LTE"
	fi
fi

# ---------------------------------------------------------------- 4 lmonitor guard

echo "4. /etc/init.d/lmonitor: flag-file guard"
if [ ! -f "$LMON" ]; then
	bad "$LMON not found"
elif grep -q 'lmonitor\.disabled' "$LMON"; then
	ok "already applied"
elif [ "$CHECK" = 1 ]; then
	todo "needs applying"
elif ! grep -q '^start_service()' "$LMON"; then
	bad "no start_service() found - layout differs, not touching it"
else
	backup "$LMON"
	awk '{ print }
	     /^start_service\(\)/ && !d { print "\t[ -f /etc/lmonitor.disabled ] && return 0"; d = 1 }
	' "$LMON" > "$WORK/lmon" && sh -n "$WORK/lmon" && cp "$WORK/lmon" "$LMON"
	if grep -q 'lmonitor\.disabled' "$LMON" && sh -n "$LMON"; then
		done_ "applied"
	else
		bad "edit failed - restore with: cp $LMON.orig $LMON"
	fi
fi

# ---------------------------------------------------------------- 5 lmonitor off

echo "5. lmonitor disabled"
if [ -f "$ROOT/etc/lmonitor.disabled" ]; then
	ok "flag file present"
elif [ "$CHECK" = 1 ]; then
	todo "flag file missing"
else
	touch "$ROOT/etc/lmonitor.disabled" && done_ "flag file created"
fi
if live && [ "$CHECK" = 0 ]; then
	/etc/init.d/lmonitor disable 2>/dev/null
	/etc/init.d/lmonitor stop 2>/dev/null
	killall lmonitor 2>/dev/null
fi
if live; then
	if ps | grep -q '[/]usr/bin/lmonitor'; then
		[ "$CHECK" = 1 ] && todo "lmonitor is running" || bad "lmonitor still running"
	else
		ok "not running"
	fi
fi

# ---------------------------------------------------------------- 6 MTU

echo "6. WAN MTU $WAN_MTU"
if ! live; then
	echo "  [skip] test mode"
else
	for i in wan2 wan26; do
		if [ "$(uci -q get network.$i.mtu)" = "$WAN_MTU" ]; then
			ok "network.$i.mtu"
		elif [ "$CHECK" = 1 ]; then
			todo "network.$i.mtu is '$(uci -q get network.$i.mtu)'"
		else
			uci set network.$i.mtu="$WAN_MTU" && done_ "network.$i.mtu set"
		fi
	done
	[ "$CHECK" = 0 ] && uci commit network
	cur=$(cat /sys/class/net/rmnet_mhi0.1/mtu 2>/dev/null)
	if [ "$cur" = "$WAN_MTU" ]; then
		ok "rmnet_mhi0.1 live MTU"
	elif [ "$CHECK" = 1 ]; then
		todo "rmnet_mhi0.1 live MTU is $cur"
	else
		ip link set rmnet_mhi0.1 mtu "$WAN_MTU" 2>/dev/null && done_ "live MTU set"
	fi
	echo "         (the uci value is not applied by quectel-CM; the watchdog"
	echo "          corrects the live MTU after each reconnect)"
fi

# ---------------------------------------------------------------- 7 watchdog

echo "7. watchdog"
if [ -f "$HERE/wan-watchdog.sh" ] && [ -f "$HERE/wan-watchdog.init" ]; then
	if cmp -s "$HERE/wan-watchdog.sh" "$ROOT/usr/bin/wan-watchdog.sh" && \
	   cmp -s "$HERE/wan-watchdog.init" "$ROOT/etc/init.d/wan-watchdog"; then
		ok "installed version matches"
	elif [ "$CHECK" = 1 ]; then
		todo "needs installing or updating"
	elif ! sh -n "$HERE/wan-watchdog.sh" || ! sh -n "$HERE/wan-watchdog.init"; then
		bad "supplied watchdog files fail syntax check - not installing"
	else
		live && /etc/init.d/wan-watchdog stop 2>/dev/null
		[ -f "$ROOT/usr/bin/wan-watchdog.sh" ] && cp "$ROOT/usr/bin/wan-watchdog.sh" "$ROOT/usr/bin/wan-watchdog.prev"
		mkdir -p "$ROOT/usr/bin" "$ROOT/etc/init.d"
		cp "$HERE/wan-watchdog.sh" "$ROOT/usr/bin/wan-watchdog.sh"
		cp "$HERE/wan-watchdog.init" "$ROOT/etc/init.d/wan-watchdog"
		chmod 755 "$ROOT/usr/bin/wan-watchdog.sh" "$ROOT/etc/init.d/wan-watchdog"
		done_ "installed"
	fi
else
	if [ -f "$ROOT/usr/bin/wan-watchdog.sh" ]; then
		ok "present (no new files supplied alongside this script)"
	else
		todo "not installed - put wan-watchdog.sh and wan-watchdog.init beside this script"
	fi
fi
if live && [ -f /etc/init.d/wan-watchdog ]; then
	if [ "$CHECK" = 0 ]; then
		/etc/init.d/wan-watchdog enable 2>/dev/null
		ps | grep -q '[w]an-watchdog.sh' || /etc/init.d/wan-watchdog start 2>/dev/null
		sleep 2
	fi
	if ps | grep -q '[w]an-watchdog.sh'; then ok "running"
	else [ "$CHECK" = 1 ] && todo "not running" || bad "not running after start"
	fi
	grep -q wan-watchdog /etc/crontabs/root 2>/dev/null && \
		echo "  [warn] a cron entry for the watchdog exists - remove it; it runs under procd now"
fi

# ---------------------------------------------------------------- 8 bands

echo "8. NR band lists (site-specific)"
if [ "$APPLY_BANDS" != "1" ]; then
	echo "  [skip] APPLY_BANDS=0"
elif ! live; then
	echo "  [skip] test mode"
else
	sa=$(ubus -t 10 call ledeat send '{"cmd":"AT+QNWPREFCFG=\"nr5g_band\""}' 2>/dev/null | grep -o '"nr5g_band",[0-9:]*' | cut -d, -f2)
	nsa=$(ubus -t 10 call ledeat send '{"cmd":"AT+QNWPREFCFG=\"nsa_nr5g_band\""}' 2>/dev/null | grep -o '"nsa_nr5g_band",[0-9:]*' | cut -d, -f2)
	if [ "$sa" = "$SA_BANDS" ] && [ "$nsa" = "$NSA_BANDS" ] && \
	   [ "$(uci -q get lte.band.nr5g_band)" = "$SA_BANDS" ] && \
	   [ "$(uci -q get lte.band.nsa_nr5g_band)" = "$NSA_BANDS" ]; then
		ok "modem and uci both set (SA $SA_BANDS, NSA $NSA_BANDS)"
	elif [ "$CHECK" = 1 ]; then
		todo "modem SA='$sa' NSA='$nsa'; uci SA='$(uci -q get lte.band.nr5g_band)' NSA='$(uci -q get lte.band.nsa_nr5g_band)'"
	else
		ubus -t 15 call ledeat send "{\"cmd\":\"AT+QNWPREFCFG=\\\"nr5g_band\\\",$SA_BANDS\"}" >/dev/null 2>&1
		ubus -t 15 call ledeat send "{\"cmd\":\"AT+QNWPREFCFG=\\\"nsa_nr5g_band\\\",$NSA_BANDS\"}" >/dev/null 2>&1
		# uci too: lte-set.sh reapplies the uci lists on any LTE settings change
		uci set lte.band.nr5g_band="$SA_BANDS"
		uci set lte.band.nsa_nr5g_band="$NSA_BANDS"
		uci commit lte
		done_ "set - modem re-attaches on the LTE restart below"
		NEED_LTE_RESTART=1
	fi
fi

# ---------------------------------------------------------------- finish

echo
if [ "$NEED_LTE_RESTART" = 1 ] && live && [ "$CHECK" = 0 ]; then
	echo "Restarting LTE so the changes take effect (~30s without internet)..."
	/etc/init.d/lte restart >/dev/null 2>&1
	sleep 30
	if ps | grep -q '[q]uectel-CM' && ps | grep -q '[l]edeat'; then
		echo "  LTE service is back up."
	else
		echo "  LTE service not fully up yet - the watchdog will restart it if needed."
	fi
	echo
fi

echo "Result: $PASS ok, $FAIL failed, $CHANGED changed this run"
[ "$FAIL" -gt 0 ] && exit 1
exit 0
