#!/usr/bin/env python3
"""
patch_ledeat.py - fix the zombie process leak in Trident ledeat

/usr/sbin/ledeat forks /sbin/hotplug-call for every modem state change and
never reaps the child: the binary imports fork() and execvp() and no member
of the wait() family at all. Roughly 50 zombies an hour. After about twelve
days of uninterrupted uptime the process table fills and fork() starts
failing system-wide - the unit answers ping but SSH, the web UI and any
restart of quectel-CM all fail.

ledeat already builds a zeroed struct sigaction on the stack and uses it
twice: once to install a SIGTERM handler, once to set SIGPIPE to SIG_IGN.
This patch repurposes the SIGTERM call into sigaction(SIGCHLD, SIG_IGN),
which makes the kernel reap children automatically. Hotplug events keep
working; nothing else changes.

Cost: the SIGTERM handler (a clean-shutdown helper that pthread_kill()s the
AT thread) is no longer installed, so SIGTERM terminates via the default
action. /etc/init.d/lte follows TERM with KILL regardless.

  0x177c  mov r0, #0xf    -> mov r0, #0x11   SIGTERM(15) -> SIGCHLD(17)
  0x1780  add r3, pc, r3  -> mov r3, #1      handler     -> SIG_IGN

.text has sh_addr == sh_offset in this build, so virtual address equals
file offset.

The MD5 check is deliberate: these offsets are valid only for this build.
After a firmware update the binary must be re-analysed, not patched blindly.

Usage: patch_ledeat.py <input> <output>
"""
import sys, hashlib

EXPECT_MD5 = "d1801ed80ae24bc0e5b88b1761ca7204"

PATCHES = [
    (0x177c, bytes.fromhex("0f00a0e3"), bytes.fromhex("1100a0e3"),
     "mov r0,#0xf (SIGTERM) -> mov r0,#0x11 (SIGCHLD)"),
    (0x1780, bytes.fromhex("03308fe0"), bytes.fromhex("0130a0e3"),
     "add r3,pc,r3 (handler) -> mov r3,#1 (SIG_IGN)"),
]

def main():
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    src, dst = sys.argv[1], sys.argv[2]
    data = bytearray(open(src, 'rb').read())

    got = hashlib.md5(data).hexdigest()
    print(f"input md5 : {got}")
    if got != EXPECT_MD5:
        print(f"REFUSING: expected {EXPECT_MD5}")
        print("This is a different build. Re-derive the offsets before patching.")
        sys.exit(1)

    for off, old, new, desc in PATCHES:
        cur = bytes(data[off:off+4])
        if cur != old:
            print(f"FAIL at 0x{off:05x}: found {cur.hex()}, expected {old.hex()}")
            sys.exit(1)
        data[off:off+4] = new
        print(f"  0x{off:05x}: {old.hex()} -> {new.hex()}   {desc}")

    open(dst, 'wb').write(data)
    print(f"output md5: {hashlib.md5(data).hexdigest()}")
    print(f"size      : {len(data)} bytes (unchanged)")

if __name__ == '__main__':
    main()
