#!/usr/bin/env bash
# Kiểm tra trạng thái driver vân tay và (mặc định) verify bằng cách chạm tay.
#
#   ./verify.sh [--status-only] [username]
set -uo pipefail

STATUS_ONLY=0
TARGET_USER="${SUDO_USER:-${USER:-}}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --status-only) STATUS_ONLY=1; shift ;;
        -h|--help)
            echo "Sử dụng: ./verify.sh [--status-only] [username]"
            exit 0 ;;
        *) TARGET_USER="$1"; shift ;;
    esac
done

PASS=0
FAIL=0
ok()   { printf '  [OK]   %s\n' "$*"; PASS=$((PASS + 1)); }
bad()  { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }
info() { printf '         %s\n' "$*"; }

echo "== Kiểm tra vân tay cho user: $TARGET_USER =="

USB_OUT="$(lsusb 2>/dev/null || true)"
if grep -q '138a:0097' <<<"$USB_OUT"; then
    ok "Cảm biến 138a:0097 hiện diện trên USB"
else
    bad "Không thấy cảm biến 138a:0097 (lsusb)"
fi

for svc in python3-validity open-fprintd; do
    state="$(systemctl is-active "$svc" 2>/dev/null || echo inactive)"
    if [[ "$state" == "active" ]]; then
        ok "Service $svc: active"
    else
        bad "Service $svc: $state"
        info "Gợi ý: sudo systemctl restart $svc ; sudo journalctl -u $svc -n 50 --no-pager"
    fi
done

enabled="$(systemctl is-enabled python3-validity 2>/dev/null || echo unknown)"
[[ "$enabled" == "enabled" ]] && ok "python3-validity enabled lúc boot" \
                               || bad "python3-validity chưa enabled (is-enabled: $enabled)"

if command -v fprintd-list >/dev/null 2>&1; then
    list_out="$(timeout 15 fprintd-list "$TARGET_USER" 2>&1 || true)"
    if grep -q 'found 1 devices' <<<"$list_out"; then
        ok "fprintd thấy thiết bị"
    else
        bad "fprintd không thấy thiết bị"
    fi
    if grep -q '^- #' <<<"$list_out" || grep -qE '^\s*- #' <<<"$list_out"; then
        ok "Đã có ngón tay enroll:"
        grep -E '^\s*- #' <<<"$list_out" | sed 's/^/         /'
    else
        bad "Chưa enroll ngón nào — chạy: sudo fprintd-enroll $TARGET_USER"
    fi
else
    bad "Không tìm thấy lệnh fprintd-list"
fi

for f in sudo sddm login; do
    if grep -q 'pam_fprintd.so' "/etc/pam.d/$f" 2>/dev/null; then
        ok "PAM /etc/pam.d/$f đã bật pam_fprintd"
    else
        info "PAM /etc/pam.d/$f chưa bật pam_fprintd (chạy lại ./install.sh để cấu hình)"
    fi
done

echo
echo "Kết quả kiểm tra trạng thái: PASS=$PASS FAIL=$FAIL"

if [[ $STATUS_ONLY -eq 1 ]]; then
    [[ $FAIL -eq 0 ]]
    exit $?
fi

if [[ ! -t 0 ]]; then
    echo "Không phải terminal tương tác — bỏ qua kiểm tra chạm tay."
    echo "Chạy ./verify.sh trực tiếp trong terminal để verify + test sudo vân tay."
    exit 0
fi

echo
echo "== Verify bằng vân tay =="
read -r -p "Nhấn Enter rồi chạm ngón đã enroll lên cảm biến... " _ || true
if sudo timeout 60 fprintd-verify "$TARGET_USER"; then
    ok "fprintd-verify khớp vân tay"
else
    bad "fprintd-verify thất bại (chạm lệch ngón? enroll lại bằng ./install.sh --skip-pam)"
fi

echo
echo "== Test sudo qua PAM vân tay =="
read -r -p "Nhấn Enter rồi chạm tay khi sudo hỏi 'Place your finger...' (xoá timestamp trước)..." _ || true
sudo -k 2>/dev/null || true
if sudo -v; then
    ok "sudo bằng vân tay thành công (không cần mật khẩu)"
else
    bad "sudo bằng vân tay thất bại — sẽ rơi xuống mật khẩu như bình thường"
fi

echo
echo "Tổng kết: PASS=$PASS FAIL=$FAIL"
[[ $FAIL -eq 0 ]]
