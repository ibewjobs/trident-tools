# How it works

## The firmware problems

### 1. The 12-day lockup (ledeat zombie leak)

`/usr/sbin/ledeat` talks to the modem. Each time the modem's state changes, it starts a helper (`/sbin/hotplug-call lte`) but never collects the helper's exit status. Every finished helper stays behind as a "zombie" entry in the process table, at about 50 an hour. After about 12 days the table (32,768 entries) is full, and the router can't start any new program. It still answers ping, so it looks alive, but SSH, the web page and the internet connection all fail. Only a power cycle clears it.

**Fix:** a 4-byte patch makes ledeat tell the kernel to clean up those helpers automatically. Details and verification: [core/ledeat-patch/README.md](../core/ledeat-patch/README.md).

### 2. No supervision of the connection manager

`quectel-CM` holds the cellular data session open. The stock startup script runs it in the background with nothing watching it. If it exits, the internet stays down while the modem still shows a good signal. On the original test unit that lasted 12 hours.

**Fix:** the watchdog checks that `quectel-CM` is running every 15 seconds and restarts the LTE service if it isn't.

### 3. lmonitor checks websites in China

`/usr/bin/lmonitor` decides whether the internet is up by contacting `www.qq.com` and similar sites, even on US units. Those checks fail often from a US cellular link. Each failure makes it reset the WAN, and the Wi-Fi drops with it.

**Fix:** lmonitor is disabled with a flag file (`/etc/lmonitor.disabled`) that its own startup script checks. That blocks every program that tries to restart it. The LTE startup script's own call to start it is commented out.

### Smaller fixes

- **MTU:** the WAN interface comes up at 1472, but the modem's framing adds 8 bytes and drops anything larger, so full-size packets are lost. The watchdog holds it at 1464. The uci setting alone doesn't stick, because `quectel-CM` creates the interface itself.
- **Clean shutdown:** the LTE startup script's `stop()` sends a polite stop signal (SIGTERM) before the force-kill, so `quectel-CM` can close its session properly.

Every file changed is first copied to `<file>.orig`. If a `.orig` already exists it is left alone, so the true stock file is always the one kept.

## The watchdog

`/usr/bin/wan-watchdog.sh` runs under procd, which restarts it if it ever stops. Every 15 seconds it checks:

| Check | What it proves |
| --- | --- |
| **T3:** ping 1.1.1.1, 8.8.8.8 or 9.9.9.9 over IPv4 | Everything works. If this passes, nothing else is tested. |
| **T1:** ping the carrier's gateway (link-local IPv6, over the WAN interface) | The radio link and data session are up |
| **T2:** ping Cloudflare/Google over IPv6 | The carrier's network routes to the internet |

When IPv4 fails, the failure is classified, and the class decides what the watchdog is allowed to do:

| Class | Meaning | Action |
| --- | --- | --- |
| **CARRIER** | Gateway unreachable: radio or data session down | Full escalation (below) |
| **CLAT** | IPv6 fine, IPv4 broken. T-Mobile runs IPv6-only, so IPv4 goes through a translation layer. | Restart the connection manager only |
| **UPSTREAM** | The carrier link is fine; the internet beyond it isn't | Log only. Nothing on the router can fix it. |

Escalation for CARRIER faults, counted in failed 15-second checks:

| Failed checks | About | Action |
| --- | --- | --- |
| 5 | 1¼ min | Log the modem's error codes, restart the LTE service |
| 16 | 4 min | Reset the modem (`AT+CFUN=1,1`), then restart LTE |
| 32+ | 8 min | Reboot, at most once an hour |

It also:

- stops lmonitor if anything restarts it (when the lmonitor fix is in place)
- holds the WAN MTU at 1464
- restarts LTE to clear zombies if their count reaches 500, in case the ledeat patch is ever undone

## The log

`/etc/wan-watchdog.log` stays quiet while the connection is healthy, except for one status line an hour:

```
2026-11-24 19:00:02 status: rsrp=-95 rsrq=-10 sinr=17 type=NR5G-SA band=NR5G-25 cc=2 sim=1 rtt=38ms loss=0% | zombies=3 memavail=175000kB procs=71
```

| Field | Meaning |
| --- | --- |
| rsrp | Signal strength, dBm. -80 is strong, -100 fair, -110 weak. |
| rsrq | Signal quality, dB. It falls when the tower is busy. |
| sinr | Signal-to-noise ratio, dB. Above 15 is good, below 5 poor. |
| type / band | SA or NSA 5G, and the primary band |
| cc | Number of carriers combined |
| rtt / loss | Ping time and packet loss to 1.1.1.1 |
| zombies | Should stay in single digits with the ledeat fix |

In NSA mode the modem software reports RSRQ and SINR from a source that isn't valid, so those show `?`.

Outages are logged with the failed layer, modem state and actions taken. The log rotates at 128 KB, about five weeks, keeping one older copy (`.0`).
