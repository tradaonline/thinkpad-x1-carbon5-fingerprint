#!/usr/bin/env bash
# Install fingerprint support for the ThinkPad X1 Carbon Gen 5 (138a:0097)
# on Arch-based distributions using the maintained python-validity stack.
#
# Run as your normal user in a terminal (the script calls sudo itself):
#   ./install.sh [--user <name>] [--finger <finger-name>] [--force-reset]
#                [--skip-enroll] [--skip-verify] [--skip-pam] [--dry-run]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_USER="${SUDO_USER:-${USER:-}}"
FINGER="right-index-finger"
FORCE_RESET=0
SKIP_ENROLL=0
SKIP_VERIFY=0
SKIP_PAM=0
DRY_RUN=0

usage() {
    cat <<'EOF'
Usage: ./install.sh [options]

  --user <username>   Account to enroll the finger for (default: $SUDO_USER/$USER)
  --finger <name>     Finger to enroll (default: right-index-finger)
  --force-reset       Factory-reset the sensor chip even if it looks paired
  --skip-enroll       Skip fingerprint enrollment
  --skip-verify       Skip the touch-to-verify test
  --skip-pam          Do not modify PAM configuration
  --dry-run           Only check + print the plan, change nothing
  -h, --help          Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --user)        TARGET_USER="$2"; shift 2 ;;
        --finger)      FINGER="$2"; shift 2 ;;
        --force-reset) FORCE_RESET=1; shift ;;
        --skip-enroll) SKIP_ENROLL=1; shift ;;
        --skip-verify) SKIP_VERIFY=1; shift ;;
        --skip-pam)    SKIP_PAM=1; shift ;;
        --dry-run)     DRY_RUN=1; shift ;;
        -h|--help)     usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

log()  { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Run a system-changing command, honouring --dry-run.
run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    [dry-run] %s\n' "$*"
    else
        "$@"
    fi
}
sudo_run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '    [dry-run] sudo %s\n' "$*"
    else
        sudo "$@"
    fi
}

[[ -n "$TARGET_USER" && "$TARGET_USER" != "root" ]] \
    || die "Target user is not clear. Run as your normal user, or pass --user <username>."

command -v pacman >/dev/null 2>&1 || die "This script targets Arch-based distributions (pacman)."

# ------------------------------------------------------------- initial checks
log "Checking the device"
command -v lsusb >/dev/null 2>&1 || die "usbutils is missing (sudo pacman -S usbutils)."
USB_OUT="$(lsusb 2>/dev/null || true)"
grep -q '138a:0097' <<<"$USB_OUT" \
    || die "Fingerprint sensor 138a:0097 not found. Current lsusb output:"$'\n'"$USB_OUT"
info "Found the 138a:0097 fingerprint sensor."

# Is the device already usable? (read-only check, always safe)
# Capture output into a variable before grepping: with pipefail,
# `cmd | grep -q` can fail spuriously on SIGPIPE when grep exits early.
fprintd_list_output() {
    timeout 15 fprintd-list "$TARGET_USER" 2>/dev/null || true
}
DEVICE_READY=0
if command -v fprintd-list >/dev/null 2>&1; then
    if grep -q 'found 1 devices' <<<"$(fprintd_list_output)"; then
        DEVICE_READY=1
    fi
fi
if [[ $DEVICE_READY -eq 1 ]]; then
    info "Device appears already paired and working — will NOT factory-reset by default."
else
    info "Device is not usable yet — will factory-reset + pair it during installation."
fi

if [[ $DRY_RUN -eq 1 ]]; then
    cat <<EOF

Installation plan for user "$TARGET_USER" (finger: $FINGER):
  1. sudo -v
  2. Remove the stock fprintd package if present (conflicts with fprintd-clients)
  3. Install AUR packages: python-validity (+ open-fprintd, fprintd-clients-git)
  4. Stop + temporarily mask python3-validity, apply USB fix: patches/patch_usb.py
  5. Factory-reset chip + download firmware + USB-reset   (force-reset=$FORCE_RESET, device-ready=$DEVICE_READY)
  6. Unmask + start python3-validity, wait for the device to register
  7. Enroll finger "$FINGER" for $TARGET_USER            (skip-enroll=$SKIP_ENROLL)
  8. Touch-to-verify test                                 (skip-verify=$SKIP_VERIFY)
  9. Configure PAM for sudo/sddm/login                    (skip-pam=$SKIP_PAM)
 10. Enable resume/suspend helper services

Re-run without --dry-run to perform the real installation.
EOF
    exit 0
fi

# --------------------------------------------------------------- installation
sudo -v   # prompt for the sudo password once in the terminal, share the timestamp

log "1/9 Removing the stock fprintd package if present"
if pacman -Q fprintd >/dev/null 2>&1; then
    sudo_run pacman -Rns --noconfirm fprintd
else
    info "No stock fprintd package installed, skipping."
fi

log "2/9 Installing python-validity (AUR) + open-fprintd + fprintd-clients"
AUR_HELPER=""
if command -v yay >/dev/null 2>&1; then
    AUR_HELPER="yay"
elif command -v paru >/dev/null 2>&1; then
    AUR_HELPER="paru"
else
    die "No AUR helper found. Install yay/paru first, or install the stack manually and re-run."
fi

install_via_helper_or_cache() {
    local pkg="$1"
    if "$AUR_HELPER" -S --noconfirm --needed "$pkg"; then
        return 0
    fi
    info "AUR helper failed for $pkg — trying the already-built packages from its cache..."
    local cache_dirs=("$HOME/.cache/yay/$pkg" "$HOME/.cache/paru/clone/$pkg")
    local built=()
    local d
    for d in "${cache_dirs[@]}"; do
        [[ -d "$d" ]] || continue
        # shellcheck disable=SC2207
        built=($(compgen -G "$d/*.pkg.tar.zst" || true))
        [[ ${#built[@]} -gt 0 ]] && break
    done
    [[ ${#built[@]} -gt 0 ]] || die "No built package for $pkg found in the $AUR_HELPER cache."
    sudo pacman -U --noconfirm "${built[@]}"
}

install_via_helper_or_cache python-validity

log "3/9 Stopping + temporarily masking python3-validity, applying the USB fix"
sudo_run systemctl stop python3-validity || true
sudo_run systemctl mask --runtime python3-validity || true
sudo_run python3 "$SCRIPT_DIR/patches/patch_usb.py"

log "4/9 Factory-reset + firmware download (if needed)"
if [[ $FORCE_RESET -eq 1 || $DEVICE_READY -eq 0 ]]; then
    if [[ -t 0 ]]; then
        read -r -p "The fingerprint chip will be factory-reset (erasing all fingers stored on it). Type 'yes' to continue: " ans
        [[ "$ans" == "yes" ]] || die "Aborted by the user."
    fi
    sudo_run mkdir -p /var/run/python-validity
    # The service is masked, so it cannot race the steps below.
    sudo_run python3 /usr/share/python-validity/playground/factory-reset.py
    sleep 3
    sudo_run validity-sensors-firmware
    sudo_run python3 "$SCRIPT_DIR/patches/usb_reset.py"
    sleep 2
else
    info "Device is already paired, skipping factory-reset and firmware download."
fi

log "5/9 Starting python3-validity and waiting for the device to register"
sudo_run systemctl unmask --runtime python3-validity || true
sudo_run systemctl reset-failed python3-validity || true
sudo_run systemctl start python3-validity

DEVICE_OK=0
for _ in $(seq 1 30); do
    if grep -q 'found 1 devices' <<<"$(fprintd_list_output)"; then
        DEVICE_OK=1
        break
    fi
    sleep 2
done
if [[ $DEVICE_OK -ne 1 ]]; then
    die "The device did not register. Check: sudo journalctl -u python3-validity -n 100 --no-pager (see Troubleshooting in README.md)."
fi
info "Device is ready."

log "6/9 Enrolling finger $FINGER for $TARGET_USER"
if [[ $SKIP_ENROLL -eq 1 ]]; then
    info "Skipped via --skip-enroll."
elif grep -q -- "$FINGER" <<<"$(fprintd_list_output)"; then
    info "Finger $FINGER is already enrolled, skipping."
else
    echo "    >>> Touch your finger on the fingerprint reader, lift it off, and touch again"
    echo "    >>> repeatedly until enrollment completes (usually about 9 touches)."
    sudo timeout 180 fprintd-enroll -f "$FINGER" "$TARGET_USER" \
        || die "Enrollment failed/timed out. Re-run this script (the device stays paired, no reset needed) and touch the reader while it waits."
fi

log "7/9 Touch-to-verify test"
if [[ $SKIP_VERIFY -eq 1 ]]; then
    info "Skipped via --skip-verify."
elif [[ -t 0 ]]; then
    read -r -p "    Press Enter, then touch the $FINGER finger on the reader to verify... " _ || true
    sudo timeout 60 fprintd-verify "$TARGET_USER" \
        || info "Verification did not match — enrollment is kept; retry anytime with ./verify.sh."
else
    info "Not an interactive terminal, skipping verify (use ./verify.sh later)."
fi

log "8/9 Configuring PAM (sudo / sddm / login)"
if [[ $SKIP_PAM -eq 1 ]]; then
    info "Skipped via --skip-pam."
else
    sudo_run python3 "$SCRIPT_DIR/patches/patch_pam.py"
fi

log "9/9 Enabling helper services"
sudo_run systemctl enable python3-validity python3-validity-suspend-hotfix \
    open-fprintd-resume open-fprintd-suspend

log "Done"
fprintd-list "$TARGET_USER" || true
cat <<EOF

Recommendations:
  - Run ./verify.sh to re-check everything (verify + sudo by fingerprint).
  - Reboot once to confirm the pairing survives a reboot.
  - Change your sudo password if you ever shared it in a chat or log.
  - See README.md, "Troubleshooting", if anything misbehaves later.
EOF
