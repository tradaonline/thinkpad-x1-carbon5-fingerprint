#!/usr/bin/env python3
"""Thêm/gỡ pam_fprintd.so trong /etc/pam.d/{sudo,sddm,login}.

Mặc định (không đối số): chèn dòng
    auth sufficient pam_fprintd.so
ngay trước dòng `auth include ...` đầu tiên của từng file (nếu có).
Vân tay đúng -> qua thẳng; sai/không chạm -> rơi xuống mật khẩu.
File gốc được backup cạnh đó: <file>.bak-fprintd-<timestamp>.

Với --remove: xoá mọi dòng chứa pam_fprintd.so khỏi các file trên.

Chạy bằng root:  sudo python3 patches/patch_pam.py [--remove]
Idempotent: có pam_fprintd.so sẵn thì bỏ qua.
"""

import datetime
import pathlib
import shutil
import sys

LINE = "auth\t\tsufficient\tpam_fprintd.so\n"

# file -> dòng neo (anchor) để chèn LINE ngay trước
TARGETS = {
    "/etc/pam.d/sudo": "auth\t\tinclude\t\tsystem-auth",
    "/etc/pam.d/sddm": "auth        include     system-login",
    "/etc/pam.d/login": "auth       include      system-local-login",
}


def add(path_str: str, anchor: str, stamp: str) -> None:
    p = pathlib.Path(path_str)
    if not p.exists():
        print(f"{path_str}: không tồn tại, bỏ qua.")
        return
    text = p.read_text()
    if "pam_fprintd.so" in text:
        print(f"{path_str}: đã cấu hình pam_fprintd, bỏ qua.")
        return
    if anchor not in text:
        print(f"{path_str}: không tìm thấy dòng neo '{anchor.strip()}', bỏ qua.")
        return
    backup = pathlib.Path(path_str + ".bak-fprintd-" + stamp)
    shutil.copy2(p, backup)
    p.write_text(text.replace(anchor, LINE + anchor, 1))
    print(f"{path_str}: đã thêm pam_fprintd (backup: {backup})")


def remove(path_str: str) -> None:
    p = pathlib.Path(path_str)
    if not p.exists():
        print(f"{path_str}: không tồn tại, bỏ qua.")
        return
    lines = p.read_text().splitlines(keepends=True)
    kept = [l for l in lines if "pam_fprintd.so" not in l]
    if len(kept) == len(lines):
        print(f"{path_str}: không có dòng pam_fprintd nào, bỏ qua.")
        return
    stamp = datetime.datetime.now().strftime("%Y%m%d%H%M%S")
    backup = pathlib.Path(path_str + ".bak-fprintd-remove-" + stamp)
    shutil.copy2(p, backup)
    p.write_text("".join(kept))
    print(f"{path_str}: đã gỡ pam_fprintd (backup: {backup})")


def main(argv: list) -> int:
    if argv and argv[0] == "--remove":
        for path_str in TARGETS:
            remove(path_str)
    elif argv:
        print(__doc__, file=sys.stderr)
        return 2
    else:
        stamp = datetime.datetime.now().strftime("%Y%m%d%H%M%S")
        for path_str, anchor in TARGETS.items():
            add(path_str, anchor, stamp)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
