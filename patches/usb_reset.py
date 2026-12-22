#!/usr/bin/env python3
"""USB-reset the 138a:0097 fingerprint sensor to clear a stale TLS session.

Use when the daemon reports garbage responses/timeouts (e.g.
get_flash_info returning 5324, or 'Unexpected TLS version 4 0')
after a half-finished init attempt.
Run as root:  sudo python3 patches/usb_reset.py [pid-hex]
"""

import sys

import usb.core


def main() -> int:
    pid = 0x0097
    if len(sys.argv) > 1:
        pid = int(sys.argv[1], 16)
    dev = usb.core.find(idVendor=0x138a, idProduct=pid)
    if dev is None:
        print(f"Device 138a:{pid:04x} not found", file=sys.stderr)
        return 1
    dev.reset()
    print(f"USB-reset done for 138a:{pid:04x}. Wait a few seconds for re-enumeration.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
