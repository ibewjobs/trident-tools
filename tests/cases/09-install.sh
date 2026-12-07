# install.sh against a fake root: components, record, config, uninstall, revert
T=$(mktemp -d); export T
mkdir -p "$T/pkg" "$T/stub" "$T/etc/init.d" "$T/usr/bin" "$T/usr/sbin" "$T/tmp"
printf '#!/bin/sh\necho 0\n' > "$T/stub/id"; chmod +x "$T/stub/id"
PATH="$T/stub:$TESTS/stubs:$ORIG_PATH"; export PATH
sh "$REPO/scripts/make-release.sh" "$T/dist" >/dev/null
gzip -dc "$T/dist/trident-tools.tar.gz" | tar -xf - -C "$T/pkg"
P="$T/pkg/trident-tools"
# point every absolute path in the installer and fixes script into $T
for f in "$P/install.sh"; do
	sed -i -e "s|/tmp/|$T/tmp/|g" -e "s|/etc/|$T/etc/|g" -e "s|/usr/bin/|$T/usr/bin/|g" \
	       -e "s|/usr/share/|$T/usr/share/|g" -e "s|/usr/sbin/|$T/usr/sbin/|g" -e "s|/var/run/|$T/run/|g" \
	       -e "s|RECORD=/etc/|RECORD=$T/etc/|; s|CONF=/etc/|CONF=$T/etc/|" "$f"
done
export ROOT="$T" TRIDENT_CONF="$T/etc/trident.conf"
# minimal stand-ins for the vendor init scripts and ledeat (see 07-apply-fixes)
printf '#!/bin/sh\nstart() {\n\t/etc/init.d/lmonitor start\n}\n\nstop() {\n\tkillall -9 ledeat\n}\n' > "$T/etc/init.d/lte"
printf '#!/bin/sh\nstart_service() {\n\ttrue\n}\n' > "$T/etc/init.d/lmonitor"
head -c 100 /dev/zero > "$T/usr/sbin/ledeat"
I() { sh "$P/install.sh" "$@" >"$T/out" 2>&1; }

I --version; check "--version prints the release" has "$T/out" "trident-tools $(cat "$REPO/VERSION")"
I --core
check "core: watchdog installed"         eval '[ -x "$T/usr/bin/wan-watchdog.sh" ] && [ -f "$T/etc/init.d/wan-watchdog" ]'
check "core: installer kept as trident-tools" eval '[ -x "$T/usr/bin/trident-tools" ]'
check "core: config created mode 600"    eval '[ "$(stat -c %a "$T/etc/trident.conf")" = 600 ]'
check "core: firmware fixes applied"     has "$T/etc/init.d/lte" "killall ledeat 2>/dev/null"
check "core: recorded"                   has "$T/etc/trident-tools.installed" "components=core"
echo "SA_NARROW=66:71" >> "$T/etc/trident.conf"
I --core
check "re-install keeps the user's config" has "$T/etc/trident.conf" "SA_NARROW=66:71"
I --bands
check "bands: scripts installed"         eval '[ -f "$T/usr/bin/band-preset.sh" ] && [ -f "$T/usr/bin/band-survey.sh" ]'
I --telegram
check "telegram: bot installed"          eval '[ -f "$T/usr/bin/tg-bot.sh" ] && [ -f "$T/etc/init.d/tg-bot" ]'
check "telegram: setup hint when no token" has "$T/out" "telegram-setup"
check "record lists all three"           has "$T/etc/trident-tools.installed" "components=core bands telegram"
I --bogus; check "unknown option refused" has "$T/out" "unknown option"
I --uninstall
check "uninstall removes scripts"        eval '[ ! -f "$T/usr/bin/wan-watchdog.sh" ] && [ ! -f "$T/usr/bin/tg-bot.sh" ] && [ ! -f "$T/usr/bin/band-preset.sh" ]'
check "uninstall keeps config and fixes" eval '[ -f "$T/etc/trident.conf" ] && grep -q "killall ledeat 2>/dev/null" "$T/etc/init.d/lte"'
I --revert-fixes
check "revert restores stock lte"        eval 'grep -q "^	killall -9 ledeat" "$T/etc/init.d/lte" && ! grep -q "killall ledeat 2>/dev/null" "$T/etc/init.d/lte"'
check "revert removes lmonitor flag"     eval '[ ! -f "$T/etc/lmonitor.disabled" ]'
# core-only package refuses add-ons
mkdir -p "$T/core"; gzip -dc "$T/dist/trident-core.tar.gz" | tar -xf - -C "$T/core"
sh "$T/core/trident-tools/install.sh" --version >/dev/null
check "core package has no add-on files" eval '[ ! -d "$T/core/trident-tools/extras" ]'
T_SAVE=$T; T=""; rm -rf "$T_SAVE"
finish
