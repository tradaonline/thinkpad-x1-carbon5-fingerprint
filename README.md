# Driver vân tay ThinkPad X1 Carbon Gen 5 (138a:0097) trên Arch Linux

Bộ script cài đặt, cấu hình PAM và kiểm tra chức năng nhận diện vân tay
cho cảm biến Validity `138a:0097` (VFS0097) trên ThinkPad X1 Carbon Gen 5,
đã kiểm chứng thực tế ngày 2026-12-22 trên Archcraft (Arch rolling,
Python 3.14, kernel 7.3).

## Tóm tắt cách hoạt động

```
  fprintd-enroll / fprintd-verify        sudo / sddm / login (PAM)
            |                                      |
            +---- D-Bus: net.reactivated.Fprint ---+
                                  |
                     open-fprintd (giả lập daemon fprintd)
                                  |
                     python-validity (daemon python3-validity)
                     - giao tiếp USB trực tiếp với cảm biến
                     - pair/flash firmware/calibrate/D-Box vân tay trên chip
                                  |
                     Validity 138a:0097 (match-on-chip)
```

Điểm mấu chốt làm được việc nằm ở `python-validity` (bản duy trì
[uunicorn/python-validity](https://github.com/uunicorn/python-validity)),
**không** phải `libfprint-vfs009x` + `validity-sensors-tools` đời cũ:
bản cũ tạo partition table không chữ ký nên sensor ROM 6.7 build 164
từ chối erase/write flash (`Failed: 04af`). Bản mới gửi partition table
có chữ ký đúng cho 0097, flash/calibrate thành công ngay lần đầu.

## Yêu cầu

- ThinkPad có cảm biến `138a:0097` (kiểm tra: `lsusb | grep 138a`)
- Arch Linux hoặc bản phái sinh có `pacman` + `yay`/`paru`
- Có mạng để tải firmware Lenovo chính hãng (`nz3gf07w.exe`)
- Chạy script bằng tài khoản thường trong terminal (script tự gọi `sudo`,
  **không** truyền mật khẩu qua stdin)

> Phạm vi: script viết riêng cho `138a:0097`. Cảm biến `138a:0090` cần
> partition signature khác (xem PR #294 của python-validity) — không dùng
> nguyên xi script này.

## Cài đặt

```bash
git clone <repo-của-bạn>  # hoặc copy thư mục này vào máy
cd thinkpad-x1c5-fingerprint
chmod +x install.sh verify.sh
./install.sh --dry-run    # xem trước kế hoạch, không thay đổi gì
./install.sh              # cài đặt thật (sẽ hỏi sudo + chạm vân tay)
```

Các tuỳ chọn:

| Tuỳ chọn         | Ý nghĩa                                                        |
|------------------|----------------------------------------------------------------|
| `--user <name>`  | Tài khoản enroll vân tay (mặc định: `$SUDO_USER` hoặc `$USER`) |
| `--finger <tên>` | Ngón enroll, mặc định `right-index-finger`                     |
| `--force-reset`  | Ép factory-reset chip vân tay dù thiết bị có vẻ đã pair        |
| `--skip-enroll`  | Bỏ qua bước enroll ngón tay                                    |
| `--skip-verify`  | Bỏ qua bước kiểm tra verify bằng cách chạm tay                 |
| `--skip-pam`     | Không sửa cấu hình PAM                                         |
| `--dry-run`      | Chỉ in kế hoạch, kiểm tra thiết bị/gói có sẵn                  |

Script làm tuần tự:

1. Gỡ gói `fprintd` chính thức nếu có (xung đột với `fprintd-clients`)
2. Cài `python-validity` (AUR 0.15) cùng `open-fprintd`, `fprintd-clients-git`
3. Dừng + mask tạm service `python3-validity` để tránh service tự khởi động
   đua với các bước thủ công, vá USB (`patches/patch_usb.py`)
4. Nếu thiết bị chưa pair (hoặc `--force-reset`): factory-reset chip,
   tải firmware bằng `validity-sensors-firmware`, USB-reset
5. Bỏ mask, khởi động service, chờ thiết bị đăng ký với `open-fprintd`
6. Enroll ngón tay (bạn chạm cảm biến theo hướng dẫn trên terminal)
7. Verify thử 1 lần chạm (trong terminal tương tác)
8. Vá PAM (`patches/patch_pam.py`) cho `sudo`, `sddm`, `login`
9. Bật service resume/suspend để vân tay sống sót sau suspend

## Sau khi cài xong

```bash
./verify.sh               # kiểm tra đầy đủ + chạm tay verify/sudo thử
./verify.sh --status-only # chỉ kiểm tra trạng thái, không cần chạm tay
fprintd-list jack         # xem danh sách ngón đã enroll
```

Enroll thêm ngón (ví dụ ngón trỏ trái):

```bash
sudo fprintd-enroll -f left-index-finger jack
```

Xoá ngón đã enroll:

```bash
sudo fprintd-delete jack
```

Gỡ cấu hình PAM (khôi phục mật khẩu-only): các file gốc được backup ở
`/etc/pam.d/*.bak-fprintd-<timestamp>`, hoặc chạy
`sudo python3 patches/patch_pam.py --remove` để chỉ xoá các dòng
`pam_fprintd.so` khỏi `sudo`/`sddm`/`login`.

Hành vi PAM sau khi cấu hình: vân tay đúng → qua thẳng; chạm sai,
không chạm hoặc hết thời gian chờ → tự rơi xuống nhập mật khẩu.

## Khắc phục sự cố

Xem log trước tiên:

```bash
sudo systemctl status python3-validity
sudo journalctl -u python3-validity -n 100 --no-pager
```

| Triệu chứng | Nguyên nhân thường gặp | Cách xử lý |
|---|---|---|
| `fprintd-list` báo `NoSuchDevice` / `No devices found` | Service chưa chạy hoặc crash lúc init | `sudo systemctl restart python3-validity`, xem journal ở trên |
| `Failed: 04af` ở `erase_flash(1)` | Đang dùng stack cũ (`validity-sensors-tools`) tạo partition table không chữ ký | Dừng stack cũ, chạy `./install.sh --force-reset` bằng bản này |
| `FileNotFoundError: ...6_07f_lenovo_mis_qm.xpfwext` | Chưa tải firmware | `sudo mkdir -p /var/run/python-validity && sudo validity-sensors-firmware` rồi restart service |
| `Unexpected TLS version 4 0` | Retry của tool cũ giữ nguyên trạng thái TLS sau lần fail đầu, tự che lỗi gốc | Đừng để tool tự retry: mask service, USB-reset (`sudo python3 patches/usb_reset.py`), chạy lại từ đầu |
| `get_flash_info` trả rác (vd `5324`), timeout, `0404`/`0401` rời rạc | Phiên TLS cũ còn treo trên chip, hoặc `set_configuration()` reset toggle phía host | USB-reset bằng `patches/usb_reset.py`, đảm bảo đã áp `patch_usb.py`, khởi động lại service |
| Mất vân tay sau suspend | Thiếu service resume/suspend | `sudo systemctl enable open-fprintd-resume open-fprintd-suspend` (script cài tự bật) |
| sudo báo khoá (faillock) sau vài lần nhập sai mật khẩu | `pam_faillock` khoá 600 giây | Kiểm tra `faillock --user <username>`, chờ hết `unlock_time` hoặc mở khoá bằng root từ TTY khác: `sudo faillock --user <username> --reset`. **Không** truyền script qua stdin của `sudo -S` (sudo sẽ đọc nhầm từng dòng thành mật khẩu và tự khoá bạn) |
| Sau khi nâng cấp Python (vd 3.13 → 3.14) module biến mất | Gói AUR cài vào `python3.X/site-packages` của bản Python cũ | Rebuild lại gói AUR cho Python hiện tại và áp lại `patch_usb.py` (xem mục Lưu ý) |

## Lưu ý bảo trì

- `patches/patch_usb.py` vá lỗi re-select USB configuration
  (phần USB của uunicorn/python-validity PR #294). Vá này nằm trong file
  của gói AUR nên sẽ bị ghi đè khi rebuild/nâng cấp `python-validity` —
  chạy lại `./install.sh` hoặc `sudo python3 patches/patch_usb.py` sau đó.
- File firmware trong `/var/run/python-validity/` nằm trên tmpfs (mất khi
  reboot), nhưng chỉ cần lúc tải lên chip lần đầu. Sau khi FWExt đã nằm
  trong flash của cảm biến thì không cần file này nữa.
- Thông tin pair (TLS cert, firmware, calibration, DB vân tay) nằm trong
  flash của cảm biến nên sống sót qua reboot và nâng cấp hệ thống.
- Đổi mật khẩu tài khoản nếu bạn từng chia sẻ mật khẩu sudo trong chat/log.

## Cấu trúc thư mục

```
.
├── README.md                 # tài liệu này
├── install.sh                # cài đặt trọn gói (chạy trong terminal)
├── verify.sh                 # kiểm tra trạng thái + verify/sudo bằng vân tay
├── patches/
│   ├── patch_usb.py          # vá set_configuration() cho validitysensor.usb
│   ├── patch_pam.py          # thêm/gỡ pam_fprintd.so trong sudo/sddm/login
│   └── usb_reset.py          # USB-reset cảm biến 138a:0097
└── .gitignore
```

## Phiên bản đã kiểm chứng

- ThinkPad X1 Carbon 5th (`20HQA020JP`), cảm biến `138a:0097`, flash W25Q80B
- Archcraft rolling, kernel 7.3.8, Python 3.14.10
- `python-validity 0.15-1`, `open-fprintd 0.7-2`,
  `fprintd-clients-git 1.90.1.r2`, firmware `6_07f_lenovo_mis_qm.xpfwext`
  (FWExt 1.2, từ Lenovo `nz3gf07w.exe`)
- Kết quả: enroll 9/9 stage, `fprintd-verify` match, `sudo` qua vân tay
  thành công sau khi xoá timestamp.
