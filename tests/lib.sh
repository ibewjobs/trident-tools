# Shared helpers for the trident-tools test suite. Sourced by cases/*.sh.
# Each case gets a sandbox $T: the scripts are copied into $T/bin with their
# absolute paths (/etc, /tmp, /usr/bin, /var/run, jshn) pointed inside $T,
# and the stubs in tests/stubs shadow ubus, ping, curl, ps, sleep, etc.

PASS=0; FAILED=0

sandbox() {
	[ -n "$T" ] && [ -d "$T" ] && rm -rf "$T"
	T=$(mktemp -d)
	export T TESTS
	mkdir -p "$T/bin" "$T/etc/init.d" "$T/tmp" "$T/run" "$T/sbin" "$T/updates" "$T/modem"
	for f in "$REPO"/core/wan-watchdog.sh "$REPO"/extras/telegram/tg-bot.sh \
	         "$REPO"/extras/bands/band-preset.sh "$REPO"/extras/bands/band-survey.sh; do
		# /tmp/ first: $T itself lives under /tmp
		sed -e "s|/tmp/|$T/tmp/|g" \
		    -e "s|/usr/share/libubox/jshn.sh|$TESTS/fake/jshn.sh|g" \
		    -e "s|/usr/bin/|$T/bin/|g" -e "s|/etc/|$T/etc/|g" \
		    -e "s|/var/run/|$T/run/|g" \
		    -e "s|/usr/sbin/ledeat|$T/sbin/ledeat|g" "$f" > "$T/bin/$(basename "$f")"
	done
	for s in lte lmonitor wan-watchdog tg-bot; do
		printf '#!/bin/sh\necho "%s $*" >> "%s/init.log"\n' "$s" "$T" > "$T/etc/init.d/$s"
		chmod +x "$T/etc/init.d/$s"
	done
	echo up > "$T/net"
	echo 25:71 > "$T/modem/sa"; echo 25:71 > "$T/modem/nsa"; echo 0 > "$T/modem/mode"; echo 0 > "$T/modem/lock"
	printf '  1 root S /usr/bin/quectel-CM\n  2 root S /usr/sbin/ledeat\n' > "$T/ps"
	echo "BOOT_GRACE=0" > "$T/etc/trident.conf"
	PATH="$TESTS/stubs:$ORIG_PATH"; export PATH
	JSHN="$TESTS/fake/jshn.sh"; export JSHN
}

cleanup() { [ -n "$T" ] && rm -rf "$T"; }

tg_on() { printf 'TG_TOKEN="test"\nTG_CHAT="1001"\n' > "$T/etc/wan-watchdog.tg"; }

check() {   # check "description" command...
	local d=$1; shift
	if "$@" >/dev/null 2>&1; then
		PASS=$((PASS + 1)); echo "  ok   $d"
	else
		FAILED=$((FAILED + 1)); echo "  FAIL $d"
	fi
}
has()  { grep -q -- "$2" "$1"; }   # has FILE PATTERN
hasnt() { ! grep -q -- "$2" "$1"; }
eq()   { [ "$1" = "$2" ]; }

finish() { cleanup; echo "  ($PASS passed, $FAILED failed)"; [ "$FAILED" -eq 0 ]; }
