#!/usr/bin/env python3
"""Add/remove pam_fprintd.so in /etc/pam.d/{sudo,sddm,login}.

Default (no arguments): insert the line
    auth sufficient pam_fprintd.so
immediately before the first `auth include ...` line of each file
(if present). Matching fingerprint -> authenticated immediately;
wrong/no touch -> falls through to the normal password stack.
Original files are backed up next to them as
<file>.bak-fprintd-<timestamp>.

With --remove: delete every line containing pam_fprintd.so from
those files.

Run as root:  sudo python3 patches/patch_pam.py [--remove]
Idempotent: files that already mention pam_fprintd.so are skipped
in add mode.
"""

import datetime
import pathlib
import shutil
import sys

LINE = "auth\t\tsufficient\tpam_fprintd.so\n"

# file -> anchor line to insert LINE directly before
TARGETS = {
    "/etc/pam.d/sudo": "auth\t\tinclude\t\tsystem-auth",
    "/etc/pam.d/sddm": "auth        include     system-login",
    "/etc/pam.d/login": "auth       include      system-local-login",
}


def add(path_str: str, anchor: str, stamp: str) -> None:
    p = pathlib.Path(path_str)
    if not p.exists():
        print(f"{path_str}: does not exist, skipping.")
        return
    text = p.read_text()
    if "pam_fprintd.so" in text:
        print(f"{path_str}: pam_fprintd already configured, skipping.")
        return
    if anchor not in text:
        print(f"{path_str}: anchor line '{anchor.strip()}' not found, skipping.")
        return
    backup = pathlib.Path(path_str + ".bak-fprintd-" + stamp)
    shutil.copy2(p, backup)
    p.write_text(text.replace(anchor, LINE + anchor, 1))
    print(f"{path_str}: added pam_fprintd (backup: {backup})")


def remove(path_str: str) -> None:
    p = pathlib.Path(path_str)
    if not p.exists():
        print(f"{path_str}: does not exist, skipping.")
        return
    lines = p.read_text().splitlines(keepends=True)
    kept = [l for l in lines if "pam_fprintd.so" not in l]
    if len(kept) == len(lines):
        print(f"{path_str}: no pam_fprintd lines, skipping.")
        return
    stamp = datetime.datetime.now().strftime("%Y%m%d%H%M%S")
    backup = pathlib.Path(path_str + ".bak-fprintd-remove-" + stamp)
    shutil.copy2(p, backup)
    p.write_text("".join(kept))
    print(f"{path_str}: removed pam_fprintd (backup: {backup})")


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
