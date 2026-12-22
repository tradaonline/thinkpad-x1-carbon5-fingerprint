# Fingerprint Reader Support for ThinkPad X1 Carbon Gen 5 (138a:0097) on Arch Linux

Scripts to install, pair, configure PAM for, and verify the Validity
fingerprint reader (`138a:0097`, VFS0097) found in the ThinkPad X1 Carbon
Gen 5, on Arch Linux and Arch-based distributions.

Tested end-to-end (pairing, firmware flashing, calibration, enrollment,
verification, `sudo` via fingerprint, login via SDDM) on 2026-12-22 on a
ThinkPad X1 Carbon 5th with Archcraft (Arch rolling), Python 3.14 and
kernel 7.3. Other ThinkPads carrying the same `138a:0097` sensor should
follow the same path, but only the X1 Carbon Gen 5 was tested with this
exact script.

> **Scope note:** the scripts in this repository target the `138a:0097`
> sensor specifically and abort if it is not found. The closely related
> `138a:0090` sensor needs a different partition-table signature (see
> "Why not the older libfprint stack?" below) and is **not** handled by
> this script as-is.

## Table of contents

- [How it works](#how-it-works)
- [Why not the older libfprint stack?](#why-not-the-older-libfprint-stack)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [What `install.sh` does, step by step](#what-installsh-does-step-by-step)
- [Manual installation](#manual-installation)
- [PAM configuration](#pam-configuration)
- [Managing fingerprints after installation](#managing-fingerprints-after-installation)
- [Verifying your setup](#verifying-your-setup)
- [After reboot and suspend](#after-reboot-and-suspend)
- [Maintenance](#maintenance)
- [Troubleshooting](#troubleshooting)
- [Security notes](#security-notes)
- [Tested versions](#tested-versions)
- [Repository layout](#repository-layout)
- [Contributing / reporting issues](#contributing--reporting-issues)
- [License](#license)

## How it works

```
  fprintd-enroll / fprintd-verify            sudo / sddm / login (PAM)
            |                                         |
            +---- D-Bus: net.reactivated.Fprint ------+
                                      |
                         open-fprintd (fprintd impersonation layer)
                                      |
                    python-validity daemon (python3-validity.service)
                    - talks to the sensor directly over USB
                    - pairs/flashes firmware/calibrates the sensor
                    - stores templates and matches on the chip itself
                                      |
                         Validity 138a:0097 (match-on-chip)
```

The fingerprint matching happens **on the sensor chip**
(match-on-chip): templates never leave the device, and the host only
learns "matched finger #N" or "no match". The daemon registers itself
with `open-fprintd` over D-Bus, so all standard `fprintd-*` client tools
and `pam_fprintd.so` work unchanged.

## Why not the older libfprint stack?

There is a well-known alternative stack
(`libfprint-vfs009x-git` + `validity-sensors-tools`) based on Marco
Trevisan's 2020 `proto9x` code. On this machine it consistently fails
during pairing:

```
Initializing flash...
Detected Flash IC: W25Q80B, 1048576 bytes
Try 1 failed with error: Failed: 04af
```

Root cause: the old stack writes a partition table **without** a
signature. The ROM in `138a:0097` sensors (6.7, build 164) accepts the
partitioning command but then refuses every subsequent flash
erase/write with status `04af`. The maintained
[uunicorn/python-validity](https://github.com/uunicorn/python-validity)
stack instead writes the partition table **with** the correct
`partition_signature` for the 0097, and pairing succeeds immediately.
For reference, the related open PR
[uunicorn/python-validity#294](https://github.com/uunicorn/python-validity/pull/294)
documents the mirror-image problem on `138a:0090` (where the signature
must *not* be sent to old ROMs) — which is why this repository's script
is explicitly scoped to the 0097. Only the USB half of that PR
("don't re-select the active USB configuration") is applied here; it
helps on the 0097 as well.

This repository therefore builds on the maintained stack:

- `python-validity` (AUR, 0.15) — the sensor driver daemon
- `open-fprintd` (AUR) — D-Bus impersonation of `fprintd`
- `fprintd-clients-git` (AUR) — `fprintd-{enroll,verify,list,delete}` and `pam_fprintd.so`

## Requirements

- A ThinkPad (or other laptop) with a `138a:0097` Validity fingerprint
  reader. Check with:

  ```bash
  lsusb | grep 138a
  # 138a:0097 Validity Sensors, Inc.
  ```

- An Arch Linux system (or Arch-based distro such as EndeavourOS,
  ArcoLinux, Archcraft, Omarchy, ...) with `pacman` and an AUR helper
  (`yay` or `paru`)
- `usbutils` (`lsusb`)
- Internet access to download the official Lenovo driver package
  (`nz3gf07w.exe`) from which the sensor firmware
  (`6_07f_lenovo_mis_qm.xpfwext`) is extracted
- A terminal for the interactive parts (sudo password prompt,
  confirmation prompt, and physically touching the sensor during
  enrollment/verification)

Run the scripts as your normal user — **not** with a `sudo` prefix and
**never** by piping the script or heredocs into `sudo -S` (sudo would
read each line as a password attempt and `pam_faillock` would lock your
account for 10 minutes; see Troubleshooting).

## Quick start

```bash
git clone https://github.com/tradaonline/thinkpad-x1-carbon5-fingerprint.git
cd thinkpad-x1-carbon5-fingerprint
chmod +x install.sh verify.sh

./install.sh --dry-run   # preview: device/package checks + full plan, changes nothing
./install.sh             # perform the real installation
./verify.sh              # status checks + touch-to-verify + sudo-by-fingerprint test
```

`install.sh` options:

| Option           | Meaning                                                          |
|------------------|------------------------------------------------------------------|
| `--user <name>`  | Account to enroll the finger for (default: `$SUDO_USER`/`$USER`) |
| `--finger <name>`| Finger to enroll, e.g. `right-index-finger` (default: right index) |
| `--force-reset`  | Factory-reset the sensor chip even if it looks already paired    |
| `--skip-enroll`  | Skip fingerprint enrollment                                      |
| `--skip-verify`  | Skip the touch-to-verify test                                    |
| `--skip-pam`     | Do not modify PAM configuration                                  |
| `--dry-run`      | Read-only checks + print the plan, change nothing                |
| `-h`, `--help`   | Show help                                                        |

Valid finger names are the usual fprintd ones, e.g.
`left/right-thumb`, `left/right-index-finger`, `-middle-finger`,
`-ring-finger`, `-little-finger`.

## What `install.sh` does, step by step

1. **Device check** — verifies `138a:0097` is present on USB and probes
   whether the device is already usable (`fprintd-list`). If it is
   already paired and working, factory-reset is skipped by default.
2. **Remove stock `fprintd`** if installed (it conflicts with
   `fprintd-clients` from the AUR).
3. **Install AUR packages** — `python-validity` together with its
   dependencies `open-fprintd` and `fprintd-clients-git`. If the AUR
   helper fails at the install phase (this can happen when there is no
   TTY for its internal sudo prompt), the script falls back to
   installing the already-built `.pkg.tar.zst` files from the helper
   cache with `pacman -U`.
4. **Stop + runtime-mask `python3-validity`** so the daemon (started by
   the package install hooks and by udev) cannot race the manual steps,
   then apply the USB fix (`patches/patch_usb.py`).
5. **Factory-reset + firmware** (only if the device is not already
   working, or `--force-reset` was given):
   - confirm interactively (`yes`),
   - `sudo python3 /usr/share/python-validity/playground/factory-reset.py`
     (this erases any fingerprints stored on the chip),
   - `sudo validity-sensors-firmware` — downloads the Lenovo driver,
     checksum-verifies it, extracts the `.xpfwext` firmware into
     `/var/run/python-validity/`,
   - USB-reset the sensor (`patches/usb_reset.py`) to clear any stale
     TLS session.
6. **Start the daemon** and wait (up to ~60 s) until the device
   registers with `open-fprintd`. On first start the daemon formats the
   flash (signed partition table), writes its TLS certificate,
   uploads and flashes the firmware, reboots the sensor, calibrates it
   and creates its internal user database. The sensor disconnecting/
   reappearing once or twice during this is normal.
7. **Enroll** your finger: the script tells you to repeatedly touch the
   reader. Enrollment takes about 9 touches.
8. **Verify** (interactive terminals only): one more touch to confirm
   the enrolled finger matches.
9. **PAM**: adds `auth sufficient pam_fprintd.so` to
   `/etc/pam.d/sudo`, `/etc/pam.d/sddm` and `/etc/pam.d/login`
   (with timestamped backups next to each file).
10. **Enable helpers**: `python3-validity`, its suspend hotfix, and the
    `open-fprintd` resume/suspend services.

## Manual installation

If you prefer to run everything by hand, the equivalent sequence is:

```bash
# 0. Sanity check
lsusb | grep 138a:0097

# 1. Remove stock fprintd (conflicts with fprintd-clients)
sudo pacman -Rns fprintd        # only if installed

# 2. Install the AUR stack (pulls in open-fprintd + fprintd-clients)
yay -S python-validity          # or paru -S python-validity

# 3. Keep the daemon from racing you, then patch the USB handling bug
sudo systemctl stop python3-validity
sudo systemctl mask --runtime python3-validity
sudo python3 patches/patch_usb.py

# 4. Factory-reset the chip and fetch the official firmware
sudo mkdir -p /var/run/python-validity
sudo python3 /usr/share/python-validity/playground/factory-reset.py
sleep 3
sudo validity-sensors-firmware
sudo python3 patches/usb_reset.py
sleep 2

# 5. Start the daemon and wait for the device to register
sudo systemctl unmask --runtime python3-validity
sudo systemctl start python3-validity
journalctl -u python3-validity -f    # watch: formatting -> firmware loaded -> calibrated -> registered
fprintd-list "$USER"                # expect: found 1 devices

# 6. Enroll + verify (touch the reader when prompted)
sudo fprintd-enroll -f right-index-finger "$USER"
sudo fprintd-verify "$USER"

# 7. Configure PAM (or run the bundled patcher)
sudo python3 patches/patch_pam.py

# 8. Helpers for suspend/resume
sudo systemctl enable python3-validity python3-validity-suspend-hotfix \
    open-fprintd-resume open-fprintd-suspend
```

## PAM configuration

`patches/patch_pam.py` inserts one line into `/etc/pam.d/sudo`,
`/etc/pam.d/sddm` and `/etc/pam.d/login`, immediately before the
existing `auth include ...` line:

```
auth		sufficient	pam_fprintd.so
```

Behaviour afterwards:

- **Fingerprint matches** → authentication succeeds immediately
  (`sufficient`), no password asked.
- **Wrong finger, no touch, or timeout** → authentication falls
  through to the normal password stack. The password prompt always
  remains available as a fallback.
- Touch the reader promptly when prompted ("Place your finger on the
  fingerprint reader"); the PAM module has a limited wait window.

Backups of the original files are written next to them as
`<file>.bak-fprintd-<timestamp>`. To undo the PAM change, either
restore a backup or run:

```bash
sudo python3 patches/patch_pam.py --remove
```

which removes only the `pam_fprintd.so` lines from the three files.

Note on SDDM: after changing `/etc/pam.d/sddm`, the fingerprint prompt
appears in the SDDM password field — touch the reader at the login
screen; if it does not match in time, just type your password instead.

## Managing fingerprints after installation

```bash
fprintd-list "$USER"                                # list enrolled fingers
sudo fprintd-enroll -f left-index-finger "$USER"    # enroll another finger
sudo fprintd-delete "$USER"                         # delete all fingers for the user
```

Each enrollment needs you to physically touch the reader repeatedly
until it reports 100% / `enroll-completed`.

## Verifying your setup

```bash
./verify.sh               # status checks + touch-to-verify + sudo test
./verify.sh --status-only # status checks only, no touching required
```

`--status-only` checks: sensor present on USB, `python3-validity` and
`open-fprintd` active, daemon enabled at boot, `fprintd` sees the
device, at least one finger enrolled, PAM enabled in
`sudo`/`sddm`/`login`. It exits non-zero if any hard check fails.

The interactive checks additionally run `fprintd-verify` and a real
`sudo -v` after clearing the sudo timestamp (`sudo -k`), so a success
there proves the PAM fingerprint path works — not a cached password.

## After reboot and suspend

- **Reboot:** pairing data (TLS certificate, firmware, calibration,
  template database) lives in the sensor's own flash, and
  `python3-validity` is enabled at boot and also started by a udev rule
  when the sensor enumerates. Nothing needs to be re-done after a
  reboot; just run `./verify.sh --status-only`.
- **Suspend/resume:** `open-fprintd-suspend` / `open-fprintd-resume`
  and `python3-validity-suspend-hotfix` are enabled by the installer.
  If the fingerprint stops working after waking, check
  `journalctl -u python3-validity` around the resume time and restart
  the daemon once: `sudo systemctl restart python3-validity`.

## Maintenance

- **Python major upgrades** (e.g. 3.13 → 3.14) break AUR Python
  packages because they install into a versioned
  `site-packages` directory. Rebuild the AUR packages
  (`yay -S python-validity` with `--rebuild` if needed) and re-apply
  the USB patch afterwards (below).
- **The USB patch gets overwritten** whenever the `python-validity`
  AUR package is rebuilt/upgraded, because it edits a file owned by
  that package. Re-run either `./install.sh` or just
  `sudo python3 patches/patch_usb.py` after such upgrades. The patcher
  is idempotent and tells you if the file is already patched.
- **Firmware file in `/var/run`:** `/var/run/python-validity/` is on
  tmpfs and disappears at reboot. The `.xpfwext` file there is only
  needed for the initial upload; once the firmware is flashed into the
  sensor it is detected from flash and the daemon no longer needs the
  file. If you ever get
  `FileNotFoundError: ...6_07f_lenovo_mis_qm.xpfwext` (e.g. you
  factory-reset the chip again), re-download it with
  `sudo validity-sensors-firmware` (the directory must exist first)
  and restart the daemon.

## Troubleshooting

Start with the daemon log — almost every failure is explained there:

```bash
sudo systemctl status python3-validity
sudo journalctl -u python3-validity -n 100 --no-pager
```

| Symptom | Likely cause | Fix |
|---|---|---|
| `fprintd-list` says `NoSuchDevice` / `No devices found` | Daemon not running, or crashed during init | `sudo systemctl restart python3-validity`, then read the journal (previous row) |
| `Failed: 04af` at `erase_flash(1)` right after partitioning | Old stack wrote an unsigned partition table; sensor ROM rejects erase/write | Stop using `validity-sensors-tools`; factory-reset and rerun `./install.sh --force-reset` (this stack writes the signed table) |
| `Failed: 0404` on partition/write, or "Flash has 11 partitions" | Corrupted partition table from an unsigned/signed mix-up | Factory-reset the chip, then re-run the installer. Do not try to keep such a table. |
| `Unexpected TLS version 4 0` after a failed attempt | The old tool retries with stale TLS state and masks the original error | Mask the service (`systemctl mask --runtime python3-validity`), USB-reset the sensor (`sudo python3 patches/usb_reset.py`), then start clean; diagnose the *first* failure, not the retries |
| Garbage responses (`Failed: 5324`), timeouts, random `0404`/`0401` | Stale TLS session from a crashed daemon, and/or host/sensor data-toggle desync from re-selecting the USB configuration | Apply `patches/patch_usb.py`, USB-reset the sensor, restart the daemon. A full power-off also clears it. |
| `FileNotFoundError: .../6_07f_lenovo_mis_qm.xpfwext` | Firmware not downloaded yet (fresh install, or `/var/run` wiped) | `sudo mkdir -p /var/run/python-validity && sudo validity-sensors-firmware`, then `sudo systemctl restart python3-validity` |
| Enrollment times out / `CancelledException` in the journal | Nobody touched the reader during the enrollment window | Re-run enrollment and keep touching repeatedly until `enroll-completed`. A timeout cancels cleanly and saves nothing — nothing is corrupted. |
| Fingerprint works, but `sudo` still asks for a password | PAM not configured, or fingerprint timed out, or you touched a different finger | Check `/etc/pam.d/sudo` contains `pam_fprintd.so` (or run `./install.sh --skip-enroll`), touch promptly, and test with `./verify.sh` |
| Works before suspend, dead after resume | Resume helper not enabled | `sudo systemctl enable open-fprintd-resume open-fprintd-suspend python3-validity-suspend-hotfix` |
| `sudo` suddenly rejects your (correct) password and says the account is locked | `pam_faillock` after repeated failures — commonly caused by feeding a script/heredoc into `sudo -S`, which reads every line as a password attempt | Check `faillock --user "$USER"`, wait out `unlock_time` (600 s by default), or unlock as root from another TTY: `sudo faillock --user "$USER" --reset`. Never pipe scripts into `sudo -S`. |
| Everything worked until a Python upgrade, now imports/modules are missing | AUR packages were built for the old Python's `site-packages` | Rebuild the AUR packages against the new Python and re-apply `patch_usb.py`; restart the daemon |
| AUR helper dies with "a terminal is required" at the install step | The helper's internal sudo has no TTY (e.g. when run from automation) | Run the installer from a real terminal; `install.sh` also falls back to installing the built packages from the helper cache with `pacman -U` |
| Sensor address keeps changing in `lsusb` (Device 007 → 016 …) | Normal: every sensor reboot/reset re-enumerates it | Ignore it; use the USB ID `138a:0097`, not the device number |

If none of the above helps, collect
`journalctl -u python3-validity -b --no-pager` plus `lsusb` output and
open an issue (see [Contributing](#contributing--reporting-issues)).
Please redact your machine serial and home-directory paths from logs
before posting them publicly.

## Security notes

- Matching is match-on-chip: fingerprint templates stay inside the
  sensor and are never uploaded to the host.
- PAM uses `sufficient`: fingerprint success is enough, but failure
  always falls back to the password — you can never lock yourself out
  of the password path by enrolling a finger.
- Factory-reset (`--force-reset`, or automatically on a not-yet-paired
  device) erases all fingerprints stored on the chip, including any
  enrolled under Windows. That is required for pairing the chip to
  this host.
- Change your account password if you have ever shared it in a chat,
  pastebin, or log.

## Tested versions

| Component | Version |
|---|---|
| Machine | ThinkPad X1 Carbon 5th (machine type 20HQ…), sensor `138a:0097`, flash Winbond W25Q80B (1 MiB) |
| OS / kernel | Archcraft (Arch rolling) / 7.3.8 |
| Python | 3.14.10 |
| `python-validity` (AUR) | 0.15-1 |
| `open-fprintd` (AUR) | 0.7-2 |
| `fprintd-clients-git` (AUR) | 1.90.1.r2.g54e56d6 |
| Sensor firmware | `6_07f_lenovo_mis_qm.xpfwext`, FWExt 1.2 (from Lenovo `nz3gf07w.exe`, SHA-512 verified by `validity-sensors-firmware`) |

Verified behaviour: enrollment completed all stages, `fprintd-verify`
returned `verify-match`, and `sudo` succeeded by fingerprint after
explicitly clearing the sudo timestamp (`sudo -k`).

## Repository layout

```
.
├── README.md                  # this document
├── LICENSE                    # MIT
├── install.sh                 # full installation (run in a terminal, as your normal user)
├── verify.sh                  # status checks + interactive verify/sudo tests
├── patches/
│   ├── patch_usb.py           # USB set_configuration fix for validitysensor.usb
│   ├── patch_pam.py           # add/remove pam_fprintd.so for sudo/sddm/login
│   └── usb_reset.py           # USB-reset the 138a:0097 sensor
└── .gitignore
```

## Contributing / reporting issues

Reports from owners of other `138a:0097` machines are especially
welcome. Please include:

- laptop model and `lsusb | grep 138a` output,
- distro, kernel, and Python version,
- `journalctl -u python3-validity -b --no-pager` around the failure
  (redact serial numbers and home paths first),
- what you ran (`./install.sh --dry-run` output is a good start) and
  what you expected to happen.

Patches fixing the USB toggle issue upstream belong in
[uunicorn/python-validity#294](https://github.com/uunicorn/python-validity/pull/294);
please avoid vendoring large changes to the daemon here.

## License

MIT — see [LICENSE](LICENSE). This project is not affiliated with
Lenovo, Synaptics/Validity, or the upstream python-validity project.
Use at your own risk; the installer factory-resets your fingerprint
sensor (erasing its stored fingerprints) as part of pairing.
