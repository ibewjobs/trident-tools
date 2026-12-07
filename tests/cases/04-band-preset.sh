# Band preset + mode control against the stateful fake modem
sandbox
BP="$T/bin/band-preset.sh"; export WD_PATH="$T/bin/wan-watchdog.sh"
m() { cat "$T/modem/$1"; }

out=$(dash "$BP" show)
check "show with nothing saved = A + auto" eval 'echo "$out" | grep -q "Band: A" && echo "$out" | grep -q "Mode: auto"'
dash "$BP" mode SA >/dev/null
check "mode sa disables NSA (mode 2)" eq "$(m mode)" 2
dash "$BP" B >/dev/null
check "B widens SA bands"          eq "$(m sa)" "25:41:71"
check "B locks to the current cell" eq "$(m lock)" "101,396970,15,25"
check "B saved with its cell"      has "$T/etc/band-preset" "cell=101 396970 25"
check "uci kept in step"           has "$T/uci" "lte.band.nr5g_band=25:41:71"
dash "$BP" mode nsa > "$T/out"
check "mode nsa keeps band B"      has "$T/etc/band-preset" "band=B"
check "warns B is idle in NSA"     has "$T/out" "has no effect"
dash "$BP" B > "$T/out"
check "B refused while in NSA"     has "$T/out" "needs the modem on SA"
dash "$BP" E >/dev/null
check "E is an alias for mode nsa" has "$T/etc/band-preset" "mode=nsa"
echo 0 > "$T/modem/mode"; echo 25:71 > "$T/modem/sa"; echo 0 > "$T/modem/lock"
dash "$BP" restore >/dev/null
check "restore re-applies band + mode" eval '[ "$(m mode)" = 1 ] && [ "$(m sa)" = 25:41:71 ] && [ "$(m lock)" = 101,396970,15,25 ]'
printf 'E\n' > "$T/etc/band-preset"
check "reads first-version preset file" eval 'dash "$BP" show | grep -q "Mode: nsa"'

# a setting that never connects falls back to A + auto
echo 'case "$(cat $T/modem/sa):$(cat $T/modem/mode)" in 25:71:0) exit 0;; *) exit 1;; esac' > "$T/net_rule"
echo 0 > "$T/modem/mode"
dash "$BP" C > "$T/out"
check "failed change reported"     has "$T/out" "did not connect"
check "fell back to A + auto"      eval '[ "$(m sa)" = 25:71 ] && [ "$(m mode)" = 0 ] && grep -q "band=A" "$T/etc/band-preset"'
rm -f "$T/net_rule"

mkdir "$T/tmp/band-survey.lock"; echo $$ > "$T/tmp/band-survey.lock/pid"
check "busy while another job holds the lock" eval 'dash "$BP" A | grep -q Busy'
rm -rf "$T/tmp/band-survey.lock"
check "rejects unknown mode" eval 'dash "$BP" mode lte | grep -q "Unknown mode"'

# band lists come from trident.conf
printf 'SA_NARROW=66:71\nSA_WIDE=66:41:71\n' >> "$T/etc/trident.conf"
dash "$BP" A >/dev/null
check "site band lists from trident.conf" eq "$(m sa)" "66:71"
finish
