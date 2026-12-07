# Bands add-on

Tools for choosing which 5G bands the modem uses, and for measuring the effect.

**Why it matters:** at a given location, some bands give fast download but weak upload, or the reverse. On T-Mobile, n41 (2.5 GHz) has wide channels for fast download, but its upload weakens quickly with distance. n25 and n71 reach farther and usually upload better. The modem doesn't know which suits you, so these tools let you test and choose.

Everything here is site-specific. Measure before you change anything permanently.

## Presets and modes

Two independent settings:

| Band preset | SA bands | Primary carrier |
| --- | --- | --- |
| **A** | `SA_NARROW` (default 25:71) | Modem chooses |
| **B** | `SA_WIDE` (default 25:41:71) | Locked to the current cell, which must be on a `SA_NARROW` band. n41 can then only add download capacity; upload stays on the locked band. |
| **C** | `SA_WIDE` | Modem chooses. n41 may become primary and carry upload. |

| Mode | Meaning |
| --- | --- |
| **auto** | SA or NSA, modem chooses |
| **sa** | 5G standalone only. If SA fails, there is no fallback to LTE until you change it. |
| **nsa** | 5G with an LTE anchor. Upload rides the LTE carrier, which can be the best upload at some sites. |

```sh
sh /usr/bin/band-preset.sh show
sh /usr/bin/band-preset.sh B
sh /usr/bin/band-preset.sh mode nsa
```

Or `/band` and `/mode` in Telegram.

Each change makes the modem reconnect (30-90 seconds offline). If it isn't back online within 2.5 minutes, it switches to A + auto and says so. Your choice is saved, so an LTE restart doesn't undo it.

## Speedtests and surveys

These need a `speedtest` command on the router: the Ookla CLI or `speedtest-cli`.

```sh
sh /usr/bin/band-survey.sh --speedtest   # one test, current settings
sh /usr/bin/band-survey.sh --once        # A then B (order alternates), 3-5 min
sh /usr/bin/band-survey.sh --report      # averages by time of day
```

Multi-day survey, at the hours in `SURVEY_HOURS`:

```sh
nohup sh /usr/bin/band-survey.sh --loop >/dev/null 2>&1 &
sh /usr/bin/band-survey.sh --stop
```

During each test it records which carriers were active. Secondary carriers only appear under load, so this is the only reliable way to see them. Results go to `/etc/band-survey.csv`. Each survey run drops the connection briefly twice and moves a few hundred MB, so it's best on an unlimited plan. Your own preset and mode are restored after every run.

For comparable results, pin a nearby server: list them with `speedtest -L`, then set `SPEEDTEST_SERVER=<id>` in `/etc/trident.conf`.

The router's CPU may limit speedtests below the radio's true peak. That affects every configuration equally, so comparisons hold; use a computer's speedtest for absolute numbers.

## Making a choice permanent

Presets are already permanent until changed. To also apply band lists at install time, for example on a replacement unit, set these in `/etc/trident.conf`:

```sh
APPLY_BANDS=1
SA_BANDS=25:71
NSA_BANDS=25:71
```
