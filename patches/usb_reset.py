#!/usr/bin/env python3
"""USB-reset cảm biến vân tay 138a:0097 để xoá phiên TLS cũ còn treo.

Dùng khi service báo lỗi rác/timeout (vd get_flash_info trả 5324,
'Unexpected TLS version 4 0') sau một lần init dở dang.
Chạy bằng root:  sudo python3 patches/usb_reset.py [pid-hex]
"""

import sys

import usb.core


def main() -> int:
    pid = 0x0097
    if len(sys.argv) > 1:
        pid = int(sys.argv[1], 16)
    dev = usb.core.find(idVendor=0x138a, idProduct=pid)
    if dev is None:
        print(f"Không tìm thấy thiết bị 138a:{pid:04x}", file=sys.stderr)
        return 1
    dev.reset()
    print(f"Đã USB-reset thiết bị 138a:{pid:04x}. Đợi vài giây để re-enumerate.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
