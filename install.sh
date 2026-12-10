#!/bin/bash
# Add the Hyggshi OS APT repository.
#   bash <(curl -fsSL https://hyggshi-os-foundation.github.io/apt-repo/install.sh)            # asks which channel
#   bash <(curl -fsSL https://hyggshi-os-foundation.github.io/apt-repo/install.sh) stable     # stable releases
#   bash <(curl -fsSL https://hyggshi-os-foundation.github.io/apt-repo/install.sh) insider    # pre-release builds
# Run it again with the other channel to switch.
set -euo pipefail

BASE_URL="https://hyggshi-os-foundation.github.io/apt-repo"
KEY_URLS=(
  "$BASE_URL/hyggshi-archive-keyring.gpg"
  "https://raw.githubusercontent.com/Hyggshi-OS-Foundation/apt-repo/gh-pages/hyggshi-archive-keyring.gpg"
)
KEYRING="${KEYRING:-/usr/share/keyrings/hyggshi-archive-keyring.gpg}"
LIST_FILE="${LIST_FILE:-/etc/apt/sources.list.d/hyggshi.list}"
EXPECTED_FPR="33F527C35036B510FFD10A1078517E50002AC314"

# --- Channel: stable (default) or insider ---
CHANNEL="${1:-${HYGGSHI_CHANNEL:-}}"
if [ -z "$CHANNEL" ]; then
  CHANNEL="stable"
  if [ -r /dev/tty ] && [ -t 1 ]; then
    echo "Chọn kênh cập nhật / Choose a channel:"
    echo "  1) stable   - bản ổn định (khuyến nghị)"
    echo "  2) insider  - bản thử nghiệm mới nhất, có thể lỗi"
    printf "Nhập 1 hoặc 2 [1]: "
    read -r answer < /dev/tty || answer=""
    case "$answer" in 2|insider|Insider|i|I) CHANNEL="insider" ;; esac
  fi
fi
case "$CHANNEL" in
  stable|insider) ;;
  *) echo "Lỗi: kênh '$CHANNEL' không hợp lệ. Dùng 'stable' hoặc 'insider'." >&2; exit 1 ;;
esac

if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi

echo "==> Đang cài đặt Hyggshi OS APT repository (kênh: $CHANNEL)..."

for tool in curl gpg; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "Lỗi: thiếu '$tool'. Cài bằng: sudo apt install curl gnupg" >&2
    exit 1
  }
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# --- Download the public key (retry on network errors, then try the mirror) ---
got=0
for url in "${KEY_URLS[@]}"; do
  echo "==> Đang tải khóa GPG: $url"
  if curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors --connect-timeout 15 \
       -o "$TMP/key.raw" "$url" && [ -s "$TMP/key.raw" ]; then
    got=1
    break
  fi
  echo "    Không tải được, thử nguồn khác..." >&2
done

if [ "$got" -ne 1 ]; then
  echo "Lỗi: không tải được khóa GPG (kiểm tra kết nối mạng, đồng hồ hệ thống rồi chạy lại)." >&2
  exit 1
fi

# --- Accept both ASCII-armored and binary keys ---
if grep -q "BEGIN PGP PUBLIC KEY BLOCK" "$TMP/key.raw"; then
  gpg --dearmor < "$TMP/key.raw" > "$TMP/key.gpg"
else
  cp "$TMP/key.raw" "$TMP/key.gpg"
fi

if ! gpg --show-keys --with-colons "$TMP/key.gpg" 2>/dev/null | grep -q "^fpr:::::::::${EXPECTED_FPR}:"; then
  echo "Lỗi: khóa tải về không đúng (fingerprint khác $EXPECTED_FPR). Dừng để đảm bảo an toàn." >&2
  exit 1
fi

$SUDO install -m 0644 "$TMP/key.gpg" "$KEYRING"

# --- Add repo source ---
echo "deb [signed-by=$KEYRING] $BASE_URL $CHANNEL main" | $SUDO tee "$LIST_FILE" > /dev/null

# --- Update package list ---
if [ "${HYGGSHI_SKIP_APT_UPDATE:-0}" != "1" ]; then
  $SUDO apt update
fi

echo ""
echo "✅ Hyggshi OS APT repository đã được thêm thành công! (kênh: $CHANNEL)"
if [ "$CHANNEL" = "insider" ]; then
  echo "   Kênh Insider có bản thử nghiệm. Quay lại bản ổn định: chạy lại script với 'stable'."
else
  echo "   Muốn thử bản mới nhất: chạy lại script với 'insider'."
fi
echo ""
echo "Các package hiện có thể cài đặt:"
echo "  sudo apt install nexfetch"
echo "  sudo apt install nexcode-ide"
echo "  sudo apt install updatecenter"
echo "  sudo apt install shortcut-manager"
echo ""
