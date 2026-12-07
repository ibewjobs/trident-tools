# Installing trident-tools

You'll run a few commands on the router itself. That means logging in to it over SSH from a computer connected to the router's Wi-Fi or Ethernet. SSH on the Trident only answers on your local network, never from the internet.

## 1. Log in to the router

| Setting | Value |
| --- | --- |
| Address | `192.168.100.1` (the router's default; yours may differ if it was changed) |
| Username | `root` |
| Password | Root SSH access isn't enabled for customers by default. Contact Chester Tech for root access to your unit. |

**Windows (Command Prompt or PowerShell).** Windows 10 and 11 include `ssh`. The router uses an older key type, so add two options:

```
ssh -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa root@192.168.100.1
```

Without them you'll see `no matching host key type found. Their offer: ssh-rsa`.

**PuTTY** works without extra options: enter `192.168.100.1`, port 22, and log in as `root`.

**Mac or Linux:** the same `ssh` command as Windows.

It's good practice to set your own root password after your first login:

```
passwd
```

## 2. Install

Paste this into the SSH window. It downloads the latest release and installs everything:

```sh
cd /tmp && curl -fsSL https://github.com/ibewjobs/trident-tools/releases/latest/download/trident-tools.tar.gz \
  | gzip -dc | tar -xf - && sh trident-tools/install.sh --all
```

For the firmware fixes and watchdog only, without the add-ons, end the command with `--core` instead of `--all`.

The installer shows each fix as `[DONE]` (applied now) or `[ OK ]` (already in place). You can safely run it again at any time.

The ledeat fix takes effect the next time the LTE connection restarts. The installer does this for you when needed, which drops the internet for about 20 seconds.

## 3. Optional: Telegram

```sh
trident-tools --telegram-setup
```

You'll need a Telegram bot first. In Telegram, message **@BotFather**, send `/newbot`, and follow the prompts. It gives you a token. Paste that token into the setup, then send your new bot any message when asked. The setup finds your chat ID, saves both, and sends a test message. See [telegram.md](telegram.md).

## 4. Check it's working

```sh
trident-tools --check
```

The first hourly status line appears in the log an hour after install:

```sh
tail -f /etc/wan-watchdog.log
```

Press Ctrl+C to stop watching the log.

## Updating

```sh
trident-tools --update
```

This downloads the newest release and installs the same parts you already have. Your settings in `/etc/trident.conf` and your Telegram setup are kept.

## Removing

```sh
trident-tools --uninstall      # stop and remove the watchdog, bot and scripts
trident-tools --revert-fixes   # optional: put back the stock firmware files
rm /usr/bin/trident-tools
```

`--uninstall` leaves the firmware fixes in place, since they're what keeps the router stable. `--revert-fixes` restores the original files from the backups made at install (`.orig` files). After that the 12-day lockup and the lmonitor resets come back.

## After a firmware update

A Chester Tech firmware update may replace the patched files. Run `trident-tools --check` afterwards:

- If it reports work to do, run `sh /tmp/trident-tools/install.sh --core` again from a fresh download.
- If it reports an **unknown ledeat build**, the update changed that program, and the 4-byte patch is not applied to it. That's deliberate, because the patch is only safe for the exact build it was made for. Please open an issue on GitHub.

## Without internet access on the router

Download `trident-tools.tar.gz` from the [releases page](https://github.com/ibewjobs/trident-tools/releases) on a computer. Copy it over, then install:

```
scp -O -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa trident-tools.tar.gz root@192.168.100.1:/tmp/
```

then on the router:

```sh
cd /tmp && gzip -dc trident-tools.tar.gz | tar -xf - && sh trident-tools/install.sh --all
```

`-O` makes `scp` use the older copy method the router understands. If your `scp` says `unknown option -- O`, leave it out.
