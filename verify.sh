#!/usr/bin/env bash
# Check the fingerprint driver status and (by default) verify by touching.
#
#   ./verify.sh [--status-only] [username]
set -uo pipefail

STATUS_ONLY=0
TARGET_USER="${SUDO_USER:-${USER:-}}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --status-only) STATUS_ONLY=1; shift ;;
        -h|--help)
            echo "Usage: ./verify.sh [--status-only] [username]"
            exit 0 ;;
        *) TARGET_USER="$1"; shift ;;
    esac
done

PASS=0
FAIL=0
ok()   { printf '  [OK]   %s\n' "$*"; PASS=$((PASS + 1)); }
bad()  { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }
info() { printf '         %s\n' "$*"; }

echo "== Fingerprint checks for user: $TARGET_USER =="

USB_OUT="$(lsusb 2>/dev/null || true)"
if grep -q '138a:0097' <<<"$USB_OUT"; then
    ok "Sensor 138a:0097 present on USB"
else
    bad "Sensor 138a:0097 not found on USB (lsusb)"
fi

for svc in python3-validity open-fprintd; do
    state="$(systemctl is-active "$svc" 2>/dev/null || echo inactive)"
    if [[ "$state" == "active" ]]; then
        ok "Service $svc: active"
    else
        bad "Service $svc: $state"
        info "Hint: sudo systemctl restart $svc ; sudo journalctl -u $svc -n 50 --no-pager"
    fi
done

enabled="$(systemctl is-enabled python3-validity 2>/dev/null || echo unknown)"
[[ "$enabled" == "enabled" ]] && ok "python3-validity enabled at boot" \
                               || bad "python3-validity not enabled at boot (is-enabled: $enabled)"

if command -v fprintd-list >/dev/null 2>&1; then
    list_out="$(timeout 15 fprintd-list "$TARGET_USER" 2>&1 || true)"
    if grep -q 'found 1 devices' <<<"$list_out"; then
        ok "fprintd sees the device"
    else
        bad "fprintd does not see the device"
    fi
    if grep -qE '^\s*- #' <<<"$list_out"; then
        ok "Enrolled fingers:"
        grep -E '^\s*- #' <<<"$list_out" | sed 's/^/         /'
    else
        bad "No fingers enrolled yet — run: sudo fprintd-enroll $TARGET_USER"
    fi
else
    bad "fprintd-list command not found"
fi

for f in sudo sddm login; do
    if grep -q 'pam_fprintd.so' "/etc/pam.d/$f" 2>/dev/null; then
        ok "PAM /etc/pam.d/$f has pam_fprintd enabled"
    else
        info "PAM /etc/pam.d/$f does not have pam_fprintd (re-run ./install.sh to configure)"
    fi
done

echo
echo "Status checks: PASS=$PASS FAIL=$FAIL"

if [[ $STATUS_ONLY -eq 1 ]]; then
    [[ $FAIL -eq 0 ]]
    exit $?
fi

if [[ ! -t 0 ]]; then
    echo "Not an interactive terminal — skipping the touch tests."
    echo "Run ./verify.sh directly in a terminal to test verify + sudo by fingerprint."
    exit 0
fi

echo
echo "== Touch-to-verify =="
read -r -p "Press Enter, then touch your enrolled finger on the reader... " _ || true
if sudo timeout 60 fprintd-verify "$TARGET_USER"; then
    ok "fprintd-verify matched your finger"
else
    bad "fprintd-verify failed (wrong finger? re-enroll with ./install.sh --skip-pam)"
fi

echo
echo "== Test sudo through PAM fingerprint =="
read -r -p "Press Enter, then touch the reader when sudo asks 'Place your finger...' (timestamp is cleared first)..." _ || true
sudo -k 2>/dev/null || true
if sudo -v; then
    ok "sudo by fingerprint succeeded (no password needed)"
else
    bad "sudo by fingerprint failed — it falls back to your password as usual"
fi

echo
echo "Summary: PASS=$PASS FAIL=$FAIL"
[[ $FAIL -eq 0 ]]
