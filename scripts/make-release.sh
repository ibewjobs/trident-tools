#!/bin/sh
#
# make-release.sh - build the release tarballs
#
#   sh scripts/make-release.sh [OUTDIR]      (default: dist/)
#
# Produces, in OUTDIR:
#   trident-tools.tar.gz   everything: core + Telegram + bands add-ons
#   trident-core.tar.gz    core only: firmware fixes + watchdog (no add-ons)
#   SHA256SUMS
#
# Both unpack to a trident-tools/ folder with install.sh at the top. The
# GitHub release workflow runs this on every v* tag and attaches the files.
#
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:-$REPO/dist}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

stage() {   # stage NAME FILES...
	d="$STAGE/$1/trident-tools"
	mkdir -p "$d"
	shift
	for f in "$@"; do
		mkdir -p "$d/$(dirname "$f")"
		cp -p "$REPO/$f" "$d/$f"
	done
	# shipped scripts must have Unix line endings and be executable
	find "$d" -name '*.sh' -o -name '*.init' | while read -r f; do
		sed -i 's/\r$//' "$f"; chmod 755 "$f"
	done
}

CORE="VERSION LICENSE README.md CHANGELOG.md install.sh config/trident.conf.example
      core/apply-trident-fixes.sh core/wan-watchdog.sh core/wan-watchdog.init
      core/ledeat-patch/patch_ledeat.py core/ledeat-patch/README.md
      docs/install.md docs/how-it-works.md"
EXTRAS="extras/telegram/tg-bot.sh extras/telegram/tg-bot.init
        extras/bands/band-preset.sh extras/bands/band-survey.sh docs/telegram.md docs/bands.md"

# shellcheck disable=SC2086
stage full $CORE $EXTRAS
# shellcheck disable=SC2086
stage core $CORE

( cd "$STAGE/full" && tar -czf "$OUT/trident-tools.tar.gz" trident-tools )
( cd "$STAGE/core" && tar -czf "$OUT/trident-core.tar.gz" trident-tools )
( cd "$OUT" && sha256sum trident-tools.tar.gz trident-core.tar.gz > SHA256SUMS )
echo "version: $(cat "$REPO/VERSION")"
echo "dist: $OUT"
