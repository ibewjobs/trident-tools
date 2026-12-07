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

## Development history

The milestones below trace how the tooling was built and proven on a live
unit before this first release. They are development phases, not tagged
releases; 1.0.0 is the first published version.

### 2026-10 — Diagnosis and the watchdog

- Traced a 12-hour outage to an unsupervised `quectel-CM`: the modem stayed
  registered with good signal while the router never plumbed the interface.
  Restarting the LTE service recovered it in ~20 s.
- Traced the ~12-day lockups to a zombie-process leak in `/usr/sbin/ledeat`
  (a forked hotplug child per modem state change, never reaped). On the
  affected unit 1,820 zombies had accumulated in 36 hours.
- Built the 3-tier reachability watchdog: classify a failure as CARRIER,
  CLAT or UPSTREAM, and escalate (restart connection manager → modem reinit
  → reboot) only for faults that are actually local.
- Derived and confirmed the 4-byte `ledeat` patch on a deployed unit:
  zombie accumulation went from ~50/hour to flat, holding for weeks.

### 2026-10 — Firmware fixes and the restore kit

- Disabled `lmonitor` at every entry point. It was health-checking a server
  in China on US units and bouncing the WAN (and Wi-Fi) on each failure.
- Held the WAN MTU at 1464 (QMAP adds 8 bytes; 1472-byte frames were
  dropped), since the uci setting alone doesn't take effect.
- Gave `lte`'s `stop()` a SIGTERM-before-SIGKILL clean shutdown.
- Packaged all of the above as the idempotent `apply-trident-fixes.sh`,
  with a `--check` mode and `.orig` backups.

### 2026-11 — Band investigation

- Measured n41's weak uplink at the site and worked out the SA vs NSA
  upload behaviour (in NSA the uplink rides the LTE anchor).
- Built `band-survey.sh` to compare band configurations with real
  speedtests across the day, capturing which carriers were active under
  load, and added hourly band/RSRQ/latency logging to the watchdog.

### 2026-11-24 — Telegram reporting

- Added optional Telegram reports (boot, outage/recovery, weak signal,
  packet loss, daily digest), with the bot token kept in a separate file so
  the shared code carries no secrets.
- Added the command bot (`/status`, `/speedtest`, `/survey`, `/reboot`, …),
  answering only the configured chat and never running message text as a
  shell command.

### 2026-11-30 — Band and mode control

- Added `/band` presets (A, B, C) and `/mode` (auto, sa, nsa) with
  automatic fallback to A + auto when a change fails to reconnect.

### 2026-12-07 — Consolidation into 1.0.0

- Merged the forked scripts into one watchdog (Telegram off by default),
  moved site settings into `/etc/trident.conf`, and added the unified
  installer, the `dash`-based test suite and the release workflow.
