#!/usr/bin/env python3
"""Vá lỗi re-select USB configuration trong validitysensor/usb.py.

Áp dụng phần "usb" của uunicorn/python-validity PR #294: gọi
dev.set_configuration() trên thiết bị đã có configuration sẽ reset
data toggle phía host nhưng không reset phía sensor, khiến các
lệnh/response bị rơi ngẫu nhiên (timeout, 0404/0401) cho tới lần
power-cycle kế tiếp. Chỉ chọn configuration khi thiết bị chưa có.

Chạy bằng root:  sudo python3 patches/patch_usb.py
Idempotent: chạy lại không sửa trùng.
"""

import glob
import importlib.util
import pathlib
import sys

OLD = """        self.dev = dev
        self.dev.default_timeout = 15000
        dev.set_configuration()
"""

NEW = """        self.dev = dev
        self.dev.default_timeout = 15000

        # Re-selecting the active configuration resets the host side data toggles only.
        # Some sensors (e.g. 138a:0090/0097) don't reset theirs, and then randomly drop
        # commands/responses (timeouts, 0404) until the next power cycle.
        # (usb part of uunicorn/python-validity PR #294)
        try:
            active = dev.get_active_configuration().bConfigurationValue
        except USBError:
            active = None

        if active != 1:
            dev.set_configuration()
"""


def find_usb_py() -> pathlib.Path:
    spec = importlib.util.find_spec("validitysensor.usb")
    if spec is not None and spec.origin:
        return pathlib.Path(spec.origin)
    candidates = sorted(
        glob.glob("/usr/lib/python3.*/site-packages/validitysensor/usb.py")
    )
    if not candidates:
        raise SystemExit(
            "Không tìm thấy validitysensor/usb.py. "
            "python-validity đã được cài chưa? (yay -S python-validity)"
        )
    return pathlib.Path(candidates[-1])


def main() -> int:
    path = find_usb_py()
    text = path.read_text()
    if "get_active_configuration" in text:
        print(f"{path}: đã được vá từ trước, bỏ qua.")
        return 0
    if OLD not in text:
        print(f"{path}: không khớp mẫu cần vá, dừng.", file=sys.stderr)
        return 1
    if not path.stat().st_mode & 0o200:
        print("File không ghi được, hãy chạy bằng sudo.", file=sys.stderr)
        return 1
    path.write_text(text.replace(OLD, NEW, 1))
    print(f"{path}: đã vá.")
    for pyc in glob.glob(str(path.parent / "__pycache__" / "usb*.pyc")):
        pathlib.Path(pyc).unlink(missing_ok=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
