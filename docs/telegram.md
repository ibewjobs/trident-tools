# Telegram add-on

Sends router reports to your phone, and lets you check and control the router from Telegram.

## Setup

1. In Telegram, message **@BotFather**, send `/newbot`, and pick a name. You get a token like `123456789:AAH...`. Treat it like a password.
2. On the router: `trident-tools --telegram-setup`. Paste the token, then send your new bot any message when asked.

The token and your chat ID are saved in `/etc/wan-watchdog.tg`, readable only by root. Telegram is off on any router without that file, or without `TG_TOKEN`/`TG_CHAT` in `/etc/trident.conf`.

Use a bot for this router only. Telegram lets just one program at a time read a bot's messages.

## Messages you'll get

| Message | When |
| --- | --- |
| Online after boot | After every start: active carriers, signal, ledeat patch status. Includes the reason if the watchdog rebooted the router. |
| Back online | After any outage over 2 minutes, or any outage where the watchdog took action: duration, which layer failed, what it did, carriers before and after |
| Network changed | Primary carrier or SA/NSA mode changed and stayed changed for 2 minutes. At most one every 5 minutes, then a summary. |
| Weak signal / recovered | RSRP below -108 dBm for 3 hours in a row, and when it recovers |
| Packet loss / cleared | 10% loss or more for 2 hours in a row, and when it clears |
| Zombie reap | ledeat's leak reached 500, meaning the patch has been undone |
| Daily summary | Once a day at 8am: uptime, outages, signal range, latency, time on each band |

The router can't reach Telegram while the internet is down, so outage messages arrive on recovery. Messages that fail to send are retried later, marked `[delayed]`.

## Bot commands

The bot only answers your own chat. Messages from anyone else are ignored and logged. It runs a fixed set of commands and never treats message text as a shell command.

| Command | Does |
| --- | --- |
| `/status` | Bands, signal, ping, uptime, last outage |
| `/log` | Last 15 lines of the watchdog log |
| `/speedtest` | Speedtest on the current bands, with the carriers seen during it * |
| `/band` | Show band preset and mode; `/band A`, `B` or `C` to switch * |
| `/mode auto`, `sa`, `nsa` | Allow SA and NSA, SA only, or NSA only * |
| `/survey` | One A/B band comparison now * |
| `/survey_start [days]` | Run the band survey for 1-14 days (default 4) * |
| `/survey_stop` | Stop it and restore your settings * |
| `/report` | Survey results by time of day * |
| `/restartlte` | Restart the connection (asks you to `/confirm`) |
| `/reboot` | Reboot the router (asks you to `/confirm`) |
| `/help` | This list |

\* needs the bands add-on.

Commands sent while the router was offline are skipped if they're more than 10 minutes old, so a `/reboot` sent yesterday can't fire today.

## Settings

In `/etc/trident.conf`: `DIGEST_HOUR`, `RSRP_LOW`, `RSRP_LOW_HOURS`, `LOSS_HIGH`, `LOSS_HIGH_HOURS`, `ALERT_MIN_OUTAGE`. If curl reports a certificate error (exit 60 or 77), set `TG_CURL_OPTS="--cacert /path/to/cacert.pem"`.
