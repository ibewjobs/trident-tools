# trident-tools: developer notes

Shell tooling for the Chester Tech Trident 5G CPE (M16M43-X75, Quectel RM551E-GL over PCIe MHI, OpenWrt Chaos Calmer/LEDE fork, firmware 3.4.2-20250303). The repo is public: see "Never commit" below.

## Platform rules (the router, not your PC)

- **Shell is BusyBox `ash`.** POSIX `sh` only: no bash arrays, `[[ ]]`, `$'..'`, `<<<`, `function`, or `echo -e`. `local` is fine (ash and dash both support it). Check with `dash -n` and `shellcheck -s sh -S error`.
- **BusyBox userland:** `ps` has no options (columns: PID USER VSZ STAT COMMAND), `ping -W` is in seconds, `sed`/`awk`/`tar` are BusyBox versions. Prefer `gzip -dc | tar -xf -` over `tar -z`.
- **curl 7.66 with OpenSSL** works over HTTPS. No `jq`. JSON is parsed with OpenWrt's `jshn` (`/usr/share/libubox/jshn.sh`).
- **No cron for services.** `/etc/init.d/lte` overwrites `/etc/crontabs/root`. Long-running things are procd services with `respawn 3600 10 0`. The trailing 0 means retry forever.
- **Modem access:** `ubus call ledeat send '{"cmd":"AT+..."}'`. JSON-escape the inner quotes: `"AT+QNWPREFCFG=\"nr5g_band\",25:71"`. `ubus call ledeat get` returns cached state (LTE_RSRP, LTE_RSRQ, LTE_SINR, LTE_TYPE, LTE_CAINFO...). Avoid `AT+C5GREG?`, which appeared to hang ledeat.
- **In NSA mode** ledeat's LTE_RSRQ/LTE_SINR are invalid (positive RSRQ). `ubus_get` blanks them.
- **Network:** T-Mobile is IPv6-only on SA (IPv4 via CLAT/nat46). WAN device is `rmnet_mhi0.1`. Carrier DNS drops ICMP; only the link-local gateway answers T1 pings.
- **Band settings** persist in modem NV. `lte-set.sh` re-applies uci `lte.band.nr5g_band` / `nsa_nr5g_band` whenever LTE settings change, so keep uci in step. `nr5g_disable_mode`: 0 both, 1 no SA, 2 no NSA. Cell lock: `AT+QNWLOCK="common/5g",PCI,ARFCN,15,BAND`; `,0` unlocks.
- **Secondary carriers only appear under load.** Sample QCAINFO during a speedtest, not at idle.

## Layout

- `core/`: what everyone gets, and the only part Chester Tech's core-only package contains. `apply-trident-fixes.sh` is idempotent and supports `--check` and `ROOT=` for testing. `wan-watchdog.sh` doubles as a library: `WD_LIB=1 . wan-watchdog.sh` loads its functions without starting the loop, which is how the add-ons reuse `net_snapshot`, `tg`, `log`, etc.
- `extras/telegram`, `extras/bands`: optional add-ons. They must keep working when the other add-on is absent.
- `config/trident.conf.example`: every user-tunable setting. Scripts set defaults, then source `/etc/trident.conf`. In add-ons, use `: "${VAR:=default}"` after sourcing the watchdog so the config wins.
- `install.sh`: router-side installer, also installed as `/usr/bin/trident-tools`.
- `tests/`: `sh tests/run.sh [filter]`. Each case runs the real scripts in a sandbox with paths rewritten into a temp dir, and stubs (`tests/stubs`) for ubus (a stateful fake modem), ping, curl (fake Telegram), ps, sleep (fake clock), etc. Add a case for every behaviour change.

## Workflow

1. Branch, change, `sh tests/run.sh`, and run shellcheck as in `.github/workflows/test.yml`.
2. Try it on the real router: `sh scripts/deploy.sh --all` (needs ssh/scp; uses the ssh-rsa options).
3. Merge to `main`. To release: bump `VERSION`, add a `CHANGELOG.md` section, then tag `v<VERSION>` and push the tag. The release workflow builds `trident-tools.tar.gz` and `trident-core.tar.gz`, and `trident-tools --update` picks them up.

Router access: `ssh -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa root@192.168.100.1`; `scp` also needs `-O`.

## Never commit

- Bot tokens, chat IDs, `/etc/wan-watchdog.tg`, or `/etc/trident.conf` from a real router. Use placeholders in docs.
- The ledeat binary, stock or patched: it's the vendor's code. The patch is shipped as offsets plus an MD5-checked script.
- Router passwords, the owner's cell IDs (PCI/ARFCN), location details, or logs from a real unit. Test fixtures use made-up values.
