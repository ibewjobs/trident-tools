# The ledeat patch

`/usr/sbin/ledeat` (firmware 3.4.2-20250303) starts `/sbin/hotplug-call lte` on every modem state change and never reaps the child. The binary imports `fork()` and `execvp()` but nothing from the `wait()` family, and it never sets `SIGCHLD` to `SIG_IGN`. Each child becomes a permanent zombie, at about 50 an hour. After about 12 days the PID space (32,768) is exhausted and `fork()` fails system-wide.

## The change

ledeat already builds a zeroed `struct sigaction` and passes it to `sigaction()` twice: once to install a SIGTERM handler, once to ignore SIGPIPE. The patch turns the SIGTERM call into `sigaction(SIGCHLD, {SIG_IGN})`, so the kernel reaps children automatically:

| File offset | Stock | Patched | Meaning |
| --- | --- | --- | --- |
| `0x177c` | `0f 00 a0 e3` | `11 00 a0 e3` | `mov r0, #15` (SIGTERM) → `mov r0, #17` (SIGCHLD) |
| `0x1780` | `03 30 8f e0` | `01 30 a0 e3` | `add r3, pc, r3` (handler) → `mov r3, #1` (SIG_IGN) |

Four bytes differ. `.text` has `sh_addr == sh_offset` in this build, so virtual addresses equal file offsets.

**Cost:** ledeat no longer has its SIGTERM clean-shutdown handler, so SIGTERM ends it with the default action. The LTE init script sends SIGKILL right after anyway.

**Result on a deployed unit:** zombie count went from about 50 an hour to flat at 3 for over four weeks.

## Safety

The patch only applies to the exact build it was analysed on:

| | MD5 |
| --- | --- |
| Stock | `d1801ed80ae24bc0e5b88b1761ca7204` |
| Patched | `f163d4a884da891e1f6ef77abb816c07` |

`apply-trident-fixes.sh` patches a copy, checks the result's MD5, and only then swaps it in. It copies first and then renames, because a running binary can't be overwritten in place. The original is kept as `ledeat.orig`. Any other build is reported as unknown and left alone.

## Patching on a computer instead

`patch_ledeat.py` does the same on a copy pulled off the router. It needs Python 3 and refuses any file whose MD5 isn't the stock one:

```
python3 patch_ledeat.py ledeat ledeat.patched
```

This repository doesn't include the ledeat binary, stock or patched. It belongs to the firmware vendor.
