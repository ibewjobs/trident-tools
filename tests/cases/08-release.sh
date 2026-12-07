# Release packaging: both tarballs build, contain the right files, nothing private
out=$(sh "$REPO/scripts/make-release.sh" "$(mktemp -d)" 2>&1)
D=$(echo "$out" | sed -n 's/^dist: //p')
check "release script ran" eval '[ -d "$D" ]'
check "full package has the add-ons"  eval 'tar -tzf "$D/trident-tools.tar.gz" | grep -q "trident-tools/extras/telegram/tg-bot.sh"'
check "core package has no add-ons"   eval '! tar -tzf "$D/trident-core.tar.gz" | grep -q extras/'
check "core package has the installer" eval 'tar -tzf "$D/trident-core.tar.gz" | grep -q "trident-tools/install.sh"'
check "no tests or CI in packages"    eval '! tar -tzf "$D/trident-tools.tar.gz" | grep -q "tests/\|\.github"'
check "no binaries in packages"       eval '! tar -tzf "$D/trident-tools.tar.gz" | grep -q "ledeat.patched\|ledeat.orig"'
check "checksums written"             eval 'cd "$D" && sha256sum -c SHA256SUMS'
check "installer reports version"     eval 'tar -xzf "$D/trident-tools.tar.gz" -C "$D" && sh "$D/trident-tools/install.sh" --version | grep -q "$(cat "$REPO/VERSION")"'
rm -rf "$D"
finish
