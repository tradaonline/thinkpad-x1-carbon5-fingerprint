#!/usr/bin/env bash
# Cài đặt driver vân tay ThinkPad X1 Carbon Gen 5 (138a:0097) trên Arch-based.
#
# Cách chạy (bằng user thường trong terminal, script tự gọi sudo):
#   ./install.sh [--user <name>] [--finger <tên-ngón>] [--force-reset]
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
Sử dụng: ./install.sh [tuỳ chọn]

  --user <username>   Tài khoản sẽ enroll vân tay (mặc định: $SUDO_USER/$USER)
  --finger <name>     Ngón tay enroll (mặc định: right-index-finger)
  --force-reset       Factory-reset chip vân tay dù thiết bị có vẻ đã pair
  --skip-enroll       Bỏ qua enroll ngón tay
  --skip-verify       Bỏ qua bước kiểm tra verify
  --skip-pam          Không sửa cấu hình PAM
  --dry-run           Chỉ kiểm tra + in kế hoạch, không thay đổi hệ thống
  -h, --help          Hiện trợ giúp này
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
        *) echo "Tuỳ chọn không rõ: $1" >&2; usage >&2; exit 2 ;;
    esac
done

log()  { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
die()  { printf 'LỖI: %s\n' "$*" >&2; exit 1; }

# Chạy lệnh thay đổi hệ thống; tôn trọng --dry-run.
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
    || die "Chưa rõ user đích. Chạy bằng user thường, hoặc thêm --user <username>."

command -v pacman >/dev/null 2>&1 || die "Script này dành cho Arch-based (pacman)."

# ---------------------------------------------------------------- kiểm tra đầu
log "Kiểm tra thiết bị"
command -v lsusb >/dev/null 2>&1 || die "Thiếu usbutils (sudo pacman -S usbutils)."
USB_OUT="$(lsusb 2>/dev/null || true)"
grep -q '138a:0097' <<<"$USB_OUT" \
    || die "Không thấy cảm biến 138a:0097. Kết quả lsusb hiện tại:"$'\n'"$USB_OUT"
info "Đã thấy cảm biến 138a:0097."

# Thiết bị đã dùng được chưa? (chỉ kiểm tra đọc, an toàn mọi lúc)
# Lưu output vào biến trước khi grep: với pipefail, `cmd | grep -q`
# có thể fail vì SIGPIPE khi grep đóng pipe sớm.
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
    info "Thiết bị có vẻ đã pair và hoạt động — mặc định sẽ KHÔNG factory-reset."
else
    info "Thiết bị chưa dùng được — sẽ factory-reset + pair trong quá trình cài."
fi

if [[ $DRY_RUN -eq 1 ]]; then
    cat <<EOF

Kế hoạch cài đặt cho user "$TARGET_USER" (ngón: $FINGER):
  1. sudo -v
  2. Gỡ gói fprintd chính thức nếu có (xung đột với fprintd-clients)
  3. Cài AUR: python-validity (+ open-fprintd, fprintd-clients-git)
  4. Stop + mask tạm thời python3-validity, vá USB: patches/patch_usb.py
  5. Factory-reset chip + tải firmware + USB-reset   (force-reset=$FORCE_RESET, device-ready=$DEVICE_READY)
  6. Unmask + start python3-validity, chờ đăng ký thiết bị
  7. Enroll ngón "$FINGER" cho $TARGET_USER        (skip-enroll=$SKIP_ENROLL)
  8. Verify thử bằng 1 lần chạm                     (skip-verify=$SKIP_VERIFY)
  9. Vá PAM cho sudo/sddm/login                     (skip-pam=$SKIP_PAM)
 10. Bật service resume/suspend

Chạy lại không có --dry-run để thực thi thật.
EOF
    exit 0
fi

# ------------------------------------------------------------------- bắt đầu cài
sudo -v   # hỏi mật khẩu sudo một lần trong terminal, dùng chung timestamp

log "1/9 Gỡ fprintd chính thức nếu có"
if pacman -Q fprintd >/dev/null 2>&1; then
    sudo_run pacman -Rns --noconfirm fprintd
else
    info "Không có gói fprintd chính thức, bỏ qua."
fi

log "2/9 Cài python-validity (AUR) + open-fprintd + fprintd-clients"
AUR_HELPER=""
if command -v yay >/dev/null 2>&1; then
    AUR_HELPER="yay"
elif command -v paru >/dev/null 2>&1; then
    AUR_HELPER="paru"
else
    die "Chưa có AUR helper. Cài yay/paru trước, hoặc tự cài tay rồi chạy lại."
fi

install_via_helper_or_cache() {
    local pkg="$1"
    if "$AUR_HELPER" -S --noconfirm --needed "$pkg"; then
        return 0
    fi
    info "Helper lỗi khi cài $pkg — thử cài gói đã build sẵn trong cache..."
    local cache_dirs=("$HOME/.cache/yay/$pkg" "$HOME/.cache/paru/clone/$pkg")
    local built=()
    local d
    for d in "${cache_dirs[@]}"; do
        [[ -d "$d" ]] || continue
        # shellcheck disable=SC2207
        built=($(compgen -G "$d/*.pkg.tar.zst" || true))
        [[ ${#built[@]} -gt 0 ]] && break
    done
    [[ ${#built[@]} -gt 0 ]] || die "Không tìm thấy gói đã build cho $pkg trong cache của $AUR_HELPER."
    sudo pacman -U --noconfirm "${built[@]}"
}

install_via_helper_or_cache python-validity

log "3/9 Dừng + mask tạm thời python3-validity, vá USB"
sudo_run systemctl stop python3-validity || true
sudo_run systemctl mask --runtime python3-validity || true
sudo_run python3 "$SCRIPT_DIR/patches/patch_usb.py"

log "4/9 Factory-reset + tải firmware (nếu cần)"
if [[ $FORCE_RESET -eq 1 || $DEVICE_READY -eq 0 ]]; then
    if [[ -t 0 ]]; then
        read -r -p "Chip vân tay sẽ bị factory-reset (xoá mọi ngón đã lưu trên chip). Gõ 'yes' để tiếp tục: " ans
        [[ "$ans" == "yes" ]] || die "Đã huỷ bởi người dùng."
    fi
    sudo_run mkdir -p /var/run/python-validity
    # Service đang mask nên không đua với lệnh này.
    sudo_run python3 /usr/share/python-validity/playground/factory-reset.py
    sleep 3
    sudo_run validity-sensors-firmware
    sudo_run python3 "$SCRIPT_DIR/patches/usb_reset.py"
    sleep 2
else
    info "Thiết bị đã pair sẵn, bỏ qua factory-reset và tải firmware."
fi

log "5/9 Khởi động python3-validity và chờ thiết bị đăng ký"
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
    die "Thiết bị chưa đăng ký được. Xem log: sudo journalctl -u python3-validity -n 100 --no-pager (mục Khắc phục sự cố trong README.md)."
fi
info "Thiết bị đã sẵn sàng."

log "6/9 Enroll ngón $FINGER cho $TARGET_USER"
if [[ $SKIP_ENROLL -eq 1 ]]; then
    info "Bỏ qua theo --skip-enroll."
elif grep -q -- "$FINGER" <<<"$(fprintd_list_output)"; then
    info "Ngón $FINGER đã được enroll từ trước, bỏ qua."
else
    echo "    >>> Hãy chạm ngón tay lên cảm biến vân tay, nhấc ra và đặt lại nhiều lần"
    echo "    >>> cho đến khi enroll hoàn tất (thường khoảng 9 lần chạm)."
    sudo timeout 180 fprintd-enroll -f "$FINGER" "$TARGET_USER" \
        || die "Enroll thất bại/timeout. Chạy lại script (đã pair sẵn nên không cần reset) và chạm tay trong lúc chờ."
fi

log "7/9 Kiểm tra verify bằng vân tay"
if [[ $SKIP_VERIFY -eq 1 ]]; then
    info "Bỏ qua theo --skip-verify."
elif [[ -t 0 ]]; then
    read -r -p "    Nhấn Enter rồi chạm ngón $FINGER lên cảm biến để verify... " _ || true
    sudo timeout 60 fprintd-verify "$TARGET_USER" \
        || info "Verify chưa khớp — không sao, enroll vẫn giữ nguyên; thử lại bằng ./verify.sh."
else
    info "Không phải terminal tương tác, bỏ qua verify (dùng ./verify.sh sau)."
fi

log "8/9 Cấu hình PAM (sudo / sddm / login)"
if [[ $SKIP_PAM -eq 1 ]]; then
    info "Bỏ qua theo --skip-pam."
else
    sudo_run python3 "$SCRIPT_DIR/patches/patch_pam.py"
fi

log "9/9 Bật service hỗ trợ"
sudo_run systemctl enable python3-validity python3-validity-suspend-hotfix \
    open-fprintd-resume open-fprintd-suspend

log "Hoàn tất"
fprintd-list "$TARGET_USER" || true
cat <<EOF

Khuyến nghị:
  - Chạy ./verify.sh để kiểm tra lại toàn bộ (verify + sudo bằng vân tay).
  - Nên khởi động lại máy một lần để chắc chắn pairing sống sót qua reboot.
  - Đổi mật khẩu sudo nếu bạn từng chia sẻ nó trong chat/log.
  - Xem README.md, mục "Khắc phục sự cố" nếu gặp lỗi khi dùng.
EOF
