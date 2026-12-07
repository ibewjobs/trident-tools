# Changelog

## 1.0.0 - 2026-12-07

First public release.

- **Core:** ledeat zombie-leak patch, LTE `stop()` clean shutdown, lmonitor disabled at every entry point, WAN MTU 1464, and the 3-tier watchdog with escalation and hourly status logging.
- **Telegram add-on:** boot, outage, network-change, signal, packet-loss and daily reports; command bot with `/status`, `/log`, `/speedtest`, `/band`, `/mode`, `/survey*`, `/report`, `/restartlte`, `/reboot`. Guided setup that finds your chat ID.
- **Bands add-on:** band presets A/B/C, SA/NSA mode control with automatic fallback, speedtest with carriers seen under load, and a multi-day A/B survey.
- One installer (`install.sh`, installed as `trident-tools`) with `--check`, `--update`, `--uninstall` and `--revert-fixes`.
- Site settings moved out of the scripts into `/etc/trident.conf`.
- In NSA mode, RSRQ and SINR are shown as `?`; the modem software reports invalid values for them there.
- The watchdog no longer sends a "restarted" message when the band survey restarts it.
