# Unit tests for watchdog helpers, loaded as a library (WD_LIB=1)
sandbox
WD_LIB=1 . "$T/bin/wan-watchdog.sh"

p() { printf '%b' "$1" | ca_parse | tr '\n' '|'; }
check "SA n41 PCC with secondaries" eq "$(p '+QCAINFO: "PCC",520110,12,"NR5G BAND 41",512\r\n+QCAINFO: "SCC",126270,10,"NR5G BAND 71",1,512,-95,-11,10\r\n+QCAINFO: "SCC",396970,5,"NR5G BAND 25",1,512,-98,-12,8\r\n+QCAINFO: "SCC",501390,12,"NR5G BAND 41",1,512,-100,-12,5\r\n')" "n41 (PCI 512)|n41 x2 + n71 + n25|n41/520110/512|"
check "SA single carrier"   eq "$(p '+QCAINFO: "PCC",396970,5,"NR5G BAND 25",233\r\n')" "n25 (PCI 233)|n25|n25/396970/233|"
check "NSA LTE anchor"      eq "$(p '+QCAINFO: "PCC",875,100,"LTE BAND 2",1,337,-97,-12,-65,10\r\n+QCAINFO: "SCC",66786,100,"LTE BAND 66",2,337,-99,-13,-66,8\r\n+QCAINFO: "SCC",126270,10,"NR5G BAND 71",1,512,-95,-11,10\r\n')" "LTE B2 (PCI 337)|LTE B2 + LTE B66 + n71|LTE B2/875/337|"
check "empty CAINFO"        eq "$(p '')" "?|?|?|"

check "fmt_dur seconds" eq "$(fmt_dur 5)" "5s"
check "fmt_dur minutes" eq "$(fmt_dur 65)" "1m 5s"
check "fmt_dur hours"   eq "$(fmt_dur 3700)" "1h 1m"
check "fmt_dur days"    eq "$(fmt_dur 90000)" "1d 1h"
check "is_int negative" is_int -108
check "is_int rejects empty" eval '! is_int ""'
check "is_int rejects decimal" eval '! is_int 1.5'

cat > "$STATE/day" <<D
S 1 -101 -11 12 SA n25 38.2 0
S 2 -104 -13 8 SA n25 45.1 0
S 3 -99 -10 15 NSA LTE_B2 30.0 20
O 4 185 CARRIER
O 5 40 CLAT
D
DG=$(digest_text "3d 4h" 3 152000 2026-11-24)
check "digest outages"  eval 'echo "$DG" | grep -q "outages: 2 (total 3m 45s), longest 3m 5s \[CARRIER\]"'
check "digest signal"   eval 'echo "$DG" | grep -q "rsrp -104..-99  sinr 8..15"'
check "digest latency"  eval 'echo "$DG" | grep -q "latency 30-45ms avg 37ms, worst loss 20%"'
check "digest bands"    eval 'echo "$DG" | grep -q "primary band: n25 2h, LTE B2 1h"'

# NSA: ledeat's RSRQ/SINR are not trusted
echo 1 > "$T/modem/mode"
net_snapshot
check "NSA hides rsrq/sinr" eval 'echo "$NS_SIG" | grep -q "not valid in NSA"'
check "NSA rsrq blanked"    eq "$MS_RSRQ" "?"
echo 0 > "$T/modem/mode"
net_snapshot
check "SA shows rsrq/sinr"  eq "$NS_SIG" "rsrp -95 rsrq -10 sinr 15"

# config file overrides defaults
echo "DIGEST_HOUR=06" >> "$T/etc/trident.conf"
check "trident.conf overrides defaults" eval '( WD_LIB=1 . "$T/bin/wan-watchdog.sh"; [ "$DIGEST_HOUR" = 06 ] )'
check "lmonitor enforcement auto=off without flag" eval '( WD_LIB=1 . "$T/bin/wan-watchdog.sh"; [ "$ENFORCE_LMONITOR_OFF" = 0 ] )'
finish
