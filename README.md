# trident-tools

Fixes and monitoring for the **Chester Tech Trident** 5G home internet router (model M16M43-X75, Quectel RM551E modem, OpenWrt-based firmware 3.4.2).

The stock firmware has three problems that make the router drop its internet connection or lock up. trident-tools fixes them on the router itself and adds a watchdog that notices outages and repairs the connection automatically. Optional add-ons send reports to your phone through Telegram and let you test and choose cellular bands.

> Not affiliated with Chester Tech Repairs or Quectel. These scripts change system files on your router. They back up every file they change and can put the originals back, but you use them at your own risk.

## What it fixes

| Problem in stock firmware | What you notice | What trident-tools does |
| --- | --- | --- |
| A modem helper program leaks a process every time the signal changes | After about 12 days the router stops responding (no web page, no internet) until unplugged | Patches 4 bytes of that program so the leak stops |
| Nothing restarts the internet connection program if it stops | Internet down for hours while the signal looks fine | Watchdog restarts it within about a minute |
| The built-in connection checker tests against websites in China | Internet and Wi-Fi drop out every few minutes | Turns that checker off; the watchdog checks properly instead |
| Packet size set 8 bytes too large | Some pages, downloads or calls stall | Holds the correct size (1464) |

## What's included

| Part | Install with | What it does |
| --- | --- | --- |
| **Core** | `--core` (default) | The firmware fixes above, plus the watchdog: checks the connection every 15 seconds, works out which layer failed (cell tower, IPv6, or IPv4 translation), and escalates from restarting the connection to resetting the modem to rebooting, only when the fault is on the router. Writes an hourly health line to `/etc/wan-watchdog.log`. |
| **Telegram** | `--telegram` | Messages to your phone: boot report, outages and recoveries, weak signal, packet loss, daily summary. A bot that answers commands like `/status`, `/speedtest`, `/band`, `/reboot`. |
| **Bands** | `--bands` | Band presets and SA/NSA mode switching, a speedtest that records which bands were active, and a multi-day survey that compares band setups at different times of day. |

The core works on its own. Chester Tech or anyone who wants only the fixes can download `trident-core.tar.gz`, which contains no add-on code.

## Install

You need to log in to the router over SSH from a computer on its local network. See [docs/install.md](docs/install.md) for step-by-step instructions, including how to connect from Windows.

On the router:

```sh
cd /tmp && curl -fsSL https://github.com/ibewjobs/trident-tools/releases/latest/download/trident-tools.tar.gz \
  | gzip -dc | tar -xf - && sh trident-tools/install.sh --all
```

Use `--core` instead of `--all` for the fixes and watchdog only. Then, for Telegram:

```sh
trident-tools --telegram-setup
```

It asks for your bot token, finds your chat ID when you message the bot, and sends a test message.

## Everyday commands

```sh
trident-tools --check        # what's installed, and is it working
trident-tools --update       # install the latest release
tail -f /etc/wan-watchdog.log
trident-tools --uninstall    # remove scripts and services
trident-tools --revert-fixes # put the stock firmware files back
```

## Settings

All settings live in `/etc/trident.conf`. Every line is commented out until you change it, so the defaults apply. See [config/trident.conf.example](config/trident.conf.example).

Band settings are **site-specific**. The right bands depend on which towers you can reach, so the defaults change nothing until you turn them on.

## Documentation

- [Installing](docs/install.md): SSH access, install, update, remove
- [How it works](docs/how-it-works.md): the problems, the watchdog's decisions, what's logged
- [Telegram add-on](docs/telegram.md): setup, messages, bot commands
- [Bands add-on](docs/bands.md): presets, modes, speedtests, surveys
- [ledeat patch](core/ledeat-patch/README.md): the 4-byte fix, and how to verify it yourself

## Development

The scripts target BusyBox `ash` on OpenWrt, so they stick to POSIX `sh`. The test suite runs them under `dash` against simulated modem, network and Telegram stubs:

```sh
sh tests/run.sh
```

Pull requests and every push run the tests and ShellCheck. Pushing a `v*` tag builds and publishes a release. See [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE). This covers the scripts in this repository only. The Trident firmware and its programs belong to their owners. This repository doesn't distribute them, only instructions and scripts that modify a copy you already have.
