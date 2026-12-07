#!/bin/sh
#
# install.sh - install, update or remove trident-tools on a Trident /
#              M16M43-X75 class 5G CPE (OpenWrt, BusyBox ash)
#
# https://github.com/ibewjobs/trident-tools
#
# First install (on the router):
#   cd /tmp && curl -fsSL https://github.com/ibewjobs/trident-tools/releases/latest/download/trident-tools.tar.gz \
#     | gzip -dc | tar -xf - && sh trident-tools/install.sh --all
#
# Once installed, this script is also at /usr/bin/trident-tools:
#
#   trident-tools --core            firmware fixes + watchdog (the default)
#   trident-tools --telegram        Telegram command bot (needs --core)
#   trident-tools --bands           band presets, survey, speedtest (needs --core)
#   trident-tools --all             all three
#   trident-tools --telegram-setup  enter a bot token, find your chat id, test
#   trident-tools --check           report what's installed and working
#   trident-tools --update          install the latest release, same add-ons
#   trident-tools --uninstall       remove the scripts and services; firmware
#                                   fixes, config and logs are kept
#   trident-tools --revert-fixes    put back the stock ledeat, lte and lmonitor
#                                   files (from their .orig backups)
#   trident-tools --version
#

REPO=ibewjobs/trident-tools
HERE=$(cd "$(dirname "$0")" && pwd)
RECORD=/etc/trident-tools.installed
CONF=/etc/trident.conf
TGCONF=/etc/wan-watchdog.tg
JSHN=/usr/share/libubox/jshn.sh

VERSION=$(cat "$HERE/VERSION" 2>/dev/null)
[ -z "$VERSION" ] && VERSION=$(sed -n 's/^version=//p' "$RECORD" 2>/dev/null)
VERSION=${VERSION:-unknown}

say()  { echo "$*"; }
step() { echo; echo "== $*"; }
die()  { echo "ERROR: $*" >&2; exit 1; }

have_pkg_dir() { [ -f "$HERE/core/wan-watchdog.sh" ]; }
installed()    { sed -n 's/^components=//p' "$RECORD" 2>/dev/null; }
is_installed() { case " $(installed) " in *" $1 "*) return 0;; esac; return 1; }

record() {   # add components to the record
	local c new=""
	for c in $(installed) "$@"; do
		case " $new " in *" $c "*) ;; *) new="$new $c" ;; esac
	done
	printf 'version=%s\ncomponents=%s\n' "$VERSION" "${new# }" > "$RECORD"
}

need_root() { [ "$(id -u 2>/dev/null)" = 0 ] || die "run as root"; }

# ---------------------------------------------------------------- core

install_core() {
	have_pkg_dir || die "core files not found next to install.sh - run it from the extracted package"
	step "core: firmware fixes + watchdog ($VERSION)"
	if [ ! -f "$CONF" ]; then
		cp "$HERE/config/trident.conf.example" "$CONF" && chmod 600 "$CONF"
		say "created $CONF (all defaults - edit it for site-specific settings)"
	fi
	# apply-trident-fixes.sh also installs and starts the watchdog sitting
	# beside it in core/
	sh "$HERE/core/apply-trident-fixes.sh" || say "(apply-trident-fixes reported problems - see above)"
	cp "$HERE/install.sh" /usr/bin/trident-tools && chmod 755 /usr/bin/trident-tools
	mkdir -p /usr/share/trident-tools
	cp "$HERE/VERSION" /usr/share/trident-tools/VERSION 2>/dev/null
	cp "$HERE/config/trident.conf.example" /usr/share/trident-tools/ 2>/dev/null
	record core
	say "core installed. Log: tail -f /etc/wan-watchdog.log"
}

# ---------------------------------------------------------------- telegram

install_telegram() {
	[ -f "$HERE/extras/telegram/tg-bot.sh" ] || die "the Telegram add-on is not in this package (core-only download?)"
	[ -f /usr/bin/wan-watchdog.sh ] || die "install --core first"
	step "telegram: command bot"
	cp "$HERE/extras/telegram/tg-bot.sh" /usr/bin/tg-bot.sh
	cp "$HERE/extras/telegram/tg-bot.init" /etc/init.d/tg-bot
	chmod 755 /usr/bin/tg-bot.sh /etc/init.d/tg-bot
	/etc/init.d/tg-bot enable
	/etc/init.d/tg-bot restart 2>/dev/null || /etc/init.d/tg-bot start
	record telegram
	if tg_configured; then
		say "bot running. Send /help to your bot."
	else
		say "installed, but no bot token yet. Run:  trident-tools --telegram-setup"
	fi
}

tg_configured() {
	( TG_TOKEN=""; TG_CHAT=""
	  [ -f "$CONF" ] && . "$CONF"; [ -f "$TGCONF" ] && . "$TGCONF"
	  [ -n "$TG_TOKEN" ] && [ -n "$TG_CHAT" ] )
}

telegram_setup() {
	local token chat resp name keys k
	[ -f "$JSHN" ] || die "$JSHN missing"
	. "$JSHN"
	step "Telegram setup"
	say "1. In Telegram, message @BotFather, send /newbot and follow the prompts."
	say "   It gives you a token like 123456789:AAH...  (keep it private)."
	printf "Paste the bot token: "; read -r token
	token=$(echo "$token" | tr -d ' \r')
	[ -n "$token" ] || die "no token entered"

	resp=$(curl -s -m 20 "https://api.telegram.org/bot$token/getMe")
	case "$resp" in *'"ok":true'*) ;; *) die "Telegram rejected that token (or the router can't reach api.telegram.org): $resp" ;; esac
	json_init; json_load "$resp"; json_select result; json_get_var name username
	say "Token OK - bot @$name"

	# the bot service would swallow the message we're about to look for
	[ -f /etc/init.d/tg-bot ] && /etc/init.d/tg-bot stop 2>/dev/null
	# clear old updates, then wait for a fresh one
	resp=$(curl -s -m 20 "https://api.telegram.org/bot$token/getUpdates?offset=-1")
	json_init; json_load "$resp" 2>/dev/null; json_select result 2>/dev/null && json_get_keys keys
	k=$(echo "$keys" | awk '{print $NF}')
	if [ -n "$k" ]; then
		json_select "$k"; json_get_var uid update_id
		curl -s -m 20 "https://api.telegram.org/bot$token/getUpdates?offset=$((uid + 1))&timeout=0" >/dev/null
	fi
	say "2. Now open a chat with @$name in Telegram and send it any message."
	say "   Waiting up to 2 minutes..."
	chat=""
	i=0
	while [ -z "$chat" ] && [ $i -lt 4 ]; do
		resp=$(curl -s -m 40 "https://api.telegram.org/bot$token/getUpdates?timeout=30")
		json_init; json_load "$resp" 2>/dev/null
		if json_select result 2>/dev/null; then
			json_get_keys keys
			for k in $keys; do
				json_select "$k"
				if json_select message; then
					json_select chat && { json_get_var chat id; json_select ..; }
					json_select ..
				fi
				json_select ..
				[ -n "$chat" ] && break
			done
		fi
		i=$((i + 1))
	done
	[ -n "$chat" ] || die "no message arrived. Run --telegram-setup again."
	say "Found your chat id: $chat"

	printf 'TG_TOKEN="%s"\nTG_CHAT="%s"\n' "$token" "$chat" > "$TGCONF"
	chmod 600 "$TGCONF"
	say "Saved to $TGCONF (mode 600)."

	[ -f /usr/bin/wan-watchdog.sh ] && sh /usr/bin/wan-watchdog.sh --test
	[ -f /etc/init.d/wan-watchdog ] && /etc/init.d/wan-watchdog restart
	[ -f /etc/init.d/tg-bot ] && /etc/init.d/tg-bot start
	say "Done. If the bot add-on is installed, send /help to @$name."
}

# ---------------------------------------------------------------- bands

install_bands() {
	[ -f "$HERE/extras/bands/band-preset.sh" ] || die "the bands add-on is not in this package (core-only download?)"
	[ -f /usr/bin/wan-watchdog.sh ] || die "install --core first"
	step "bands: presets, survey, speedtest"
	cp "$HERE/extras/bands/band-preset.sh" "$HERE/extras/bands/band-survey.sh" /usr/bin/
	chmod 755 /usr/bin/band-preset.sh /usr/bin/band-survey.sh
	record bands
	command -v speedtest >/dev/null 2>&1 || \
		say "note: no 'speedtest' command found - survey and /speedtest need the Ookla or speedtest-cli client"
	say "installed. Try:  sh /usr/bin/band-preset.sh show"
	[ -f /etc/init.d/tg-bot ] && /etc/init.d/tg-bot restart 2>/dev/null
	return 0
}

# ---------------------------------------------------------------- check

check() {
	step "trident-tools $VERSION - installed: $(installed)"
	if have_pkg_dir; then
		sh "$HERE/core/apply-trident-fixes.sh" --check
	fi
	step "services"
	for s in wan-watchdog tg-bot; do
		[ -f /etc/init.d/$s ] || continue
		if ps | grep -q "[/]usr/bin/$s.sh"; then say "  $s: running"; else say "  $s: NOT running"; fi
	done
	if tg_configured; then say "  telegram: configured"; else say "  telegram: not configured"; fi
	[ -f /usr/bin/band-preset.sh ] && { step "bands"; sh /usr/bin/band-preset.sh show 2>/dev/null | sed -n '1,4p'; }
	step "recent log"
	tail -5 /etc/wan-watchdog.log 2>/dev/null
}

# ---------------------------------------------------------------- update

latest_tag() {   # follows the releases/latest redirect; no API, no jq
	curl -s -m 20 -o /dev/null -w '%{redirect_url}' "https://github.com/$REPO/releases/latest" \
		| sed -n 's|.*/tag/\([^/?]*\).*|\1|p'
}

update() {
	local tag comps tmp
	tag=$(latest_tag)
	[ -n "$tag" ] || die "couldn't find the latest release (is the connection up?)"
	if [ "v$VERSION" = "$tag" ] || [ "$VERSION" = "$tag" ]; then
		say "already on the latest release ($tag)"; return 0
	fi
	comps=$(installed); comps=${comps:-core}
	say "updating $VERSION -> $tag ($comps)"
	tmp=/tmp/trident-tools-update.$$
	mkdir -p "$tmp"
	curl -fsSL -m 120 "https://github.com/$REPO/releases/download/$tag/trident-tools.tar.gz" \
		| gzip -dc | tar -xf - -C "$tmp" || die "download failed"
	[ -f "$tmp/trident-tools/install.sh" ] || die "downloaded package looks wrong"
	set --
	for c in $comps; do set -- "$@" "--$c"; done
	sh "$tmp/trident-tools/install.sh" "$@"
	rm -rf "$tmp"
}

# ---------------------------------------------------------------- remove

uninstall() {
	step "removing trident-tools services and scripts"
	for s in tg-bot wan-watchdog; do
		[ -f /etc/init.d/$s ] || continue
		/etc/init.d/$s stop 2>/dev/null; /etc/init.d/$s disable 2>/dev/null
		rm -f /etc/init.d/$s
	done
	[ -f /var/run/band-survey.pid ] && kill "$(cat /var/run/band-survey.pid)" 2>/dev/null
	rm -f /usr/bin/wan-watchdog.sh /usr/bin/tg-bot.sh /usr/bin/band-preset.sh /usr/bin/band-survey.sh
	rm -rf /usr/share/trident-tools /tmp/wan-watchdog.d /tmp/tg-bot.d /tmp/band-survey.d
	rm -f "$RECORD"
	say "removed. Kept: $CONF, $TGCONF, logs in /etc, and the firmware fixes."
	say "To undo the firmware fixes too:  trident-tools --revert-fixes"
	say "Then:  rm /usr/bin/trident-tools"
}

revert_fixes() {
	step "reverting firmware fixes to the stock files"
	if [ -f /usr/sbin/ledeat.orig ]; then
		cp /usr/sbin/ledeat.orig /usr/sbin/ledeat.new && mv /usr/sbin/ledeat.new /usr/sbin/ledeat
		say "  ledeat: stock binary restored (the zombie leak returns)"
	fi
	for f in /etc/init.d/lte /etc/init.d/lmonitor; do
		[ -f "$f.orig" ] && cp "$f.orig" "$f" && say "  $f: restored"
	done
	rm -f /etc/lmonitor.disabled
	/etc/init.d/lmonitor enable 2>/dev/null
	say "  lmonitor re-enabled"
	say "Restarting LTE so the stock files take effect..."
	/etc/init.d/lte restart >/dev/null 2>&1
	say "done. The WAN MTU setting in uci is left as is."
}

# ---------------------------------------------------------------- main

[ $# -eq 0 ] && set -- --core
case "$1" in
	--version|-v) echo "trident-tools $VERSION"; exit 0 ;;
	--help|-h)    sed -n '2,30p' "$0"; exit 0 ;;
esac
need_root
for a in "$@"; do
	case "$a" in
		--core)           install_core ;;
		--telegram)       is_installed core || install_core; install_telegram ;;
		--bands)          is_installed core || install_core; install_bands ;;
		--all)            install_core
		                  [ -f "$HERE/extras/telegram/tg-bot.sh" ] && install_telegram
		                  [ -f "$HERE/extras/bands/band-preset.sh" ] && install_bands ;;
		--telegram-setup) telegram_setup ;;
		--check)          check ;;
		--update)         update ;;
		--uninstall)      uninstall ;;
		--revert-fixes)   revert_fixes ;;
		*) die "unknown option $a (see --help)" ;;
	esac
done
