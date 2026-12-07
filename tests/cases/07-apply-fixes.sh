# apply-trident-fixes.sh against a synthetic filesystem (ROOT=...)
# The fixtures are minimal stand-ins with the same structure as the vendor
# files; no vendor code is included.
T=$(mktemp -d); export T
R="$T/root"; mkdir -p "$R/etc/init.d" "$R/usr/sbin" "$R/tmp"
cat > "$R/etc/init.d/lte" <<'F'
#!/bin/sh /etc/rc.common
START=80
start() {
	/etc/init.d/lmonitor stop
	echo starting
	/etc/init.d/lmonitor start
}

stop() {
	killall -9 ledeat
	killall -9 quectel-CM
}
F
cat > "$R/etc/init.d/lmonitor" <<'F'
#!/bin/sh /etc/rc.common
START=88
USE_PROCD=1
start_service() {
	procd_open_instance
	procd_set_param command /usr/bin/lmonitor
	procd_close_instance
}
F
head -c 25920 /dev/zero > "$R/usr/sbin/ledeat"
F() { ROOT="$R" TRIDENT_CONF="$R/etc/trident.conf" sh "$REPO/core/apply-trident-fixes.sh" "$@" 2>&1; }

out=$(F --check)
check "check mode reports work to do"      eval 'echo "$out" | grep -q "\[TODO\] needs applying"'
check "check mode changes nothing"         eval '[ ! -f "$R/etc/init.d/lte.orig" ]'
check "unknown ledeat build is not patched" eval 'echo "$out" | grep -q "unknown build"'
F >/dev/null
check "lte stop() sends TERM first"        has "$R/etc/init.d/lte" "^	killall ledeat 2>/dev/null"
check "lte no longer starts lmonitor"      has "$R/etc/init.d/lte" "^#	/etc/init.d/lmonitor start"
check "lte still valid shell"              sh -n "$R/etc/init.d/lte"
check "lmonitor guard added"               has "$R/etc/init.d/lmonitor" "lmonitor.disabled ] && return 0"
check "lmonitor flag file created"         eval '[ -f "$R/etc/lmonitor.disabled" ]'
check "stock files backed up"              eval '[ -f "$R/etc/init.d/lte.orig" ] && [ -f "$R/etc/init.d/lmonitor.orig" ]'
check "ledeat left untouched"              eval 'cmp -s "$R/usr/sbin/ledeat" /dev/null || [ "$(wc -c < "$R/usr/sbin/ledeat")" = 25920 ]'
cp "$R/etc/init.d/lte" "$T/lte.after"
out=$(F)
check "second run is a no-op"              eval 'cmp -s "$R/etc/init.d/lte" "$T/lte.after" && ! echo "$out" | grep -q "\[DONE\]"'
check "backup keeps the true stock file"   eval 'grep -q "^	/etc/init.d/lmonitor start" "$R/etc/init.d/lte.orig"'
rm -rf "$T"; T=""
finish
