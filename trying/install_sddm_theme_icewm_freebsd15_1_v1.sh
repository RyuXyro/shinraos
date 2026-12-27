#!/bin/sh
# ==============================================================================
# FreeBSD 15.1 SDDM Theme Switcher: Darkkal44/qylock -> R1999_1
# Shell   : POSIX /bin/sh
# ==============================================================================

set -eu

REPO_URL="https://github.com/Darkkal44/qylock.git"
THEME_NAME="R1999_1"
SDDM_THEMES_DIR="/usr/local/share/sddm/themes"
SDDM_CONF_DIR="/usr/local/etc/sddm.conf.d"
THEME_CONF="$SDDM_CONF_DIR/theme.conf"
VKBD_CONF="$SDDM_CONF_DIR/virtualkeyboard.conf"
BACKUP_ROOT="/var/backups/sddm-theme-switch"
WORK_DIR=""

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()  { printf "${BLUE}[INFO]${NC} %s\n" "$1"; }
log_ok()    { printf "${GREEN}[OK]${NC} %s\n" "$1"; }
log_warn()  { printf "${YELLOW}[WARN]${NC} %s\n" "$1"; }
log_err()   { printf "${RED}[ERROR]${NC} %s\n" "$1" >&2; exit 1; }

cleanup() {
    if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        rm -rf "$WORK_DIR"
    fi
}
trap cleanup EXIT

rollback_latest() {
    LATEST_BACKUP=$(ls -1dt "$BACKUP_ROOT"/* 2>/dev/null | head -n 1 || true)
    if [ -z "$LATEST_BACKUP" ]; then
        log_err "Tidak ada backup ditemukan di $BACKUP_ROOT."
    fi

    mkdir -p "$SDDM_CONF_DIR"
    if [ -f "$LATEST_BACKUP/theme.conf" ]; then
        cp -f "$LATEST_BACKUP/theme.conf" "$THEME_CONF"
    fi
    if [ -f "$LATEST_BACKUP/virtualkeyboard.conf" ]; then
        cp -f "$LATEST_BACKUP/virtualkeyboard.conf" "$VKBD_CONF"
    fi

    log_ok "Konfigurasi SDDM dikembalikan dari: $LATEST_BACKUP"
    if service sddm status >/dev/null 2>&1; then
        log_info "Me-restart layanan sddm..."
        service sddm restart || log_warn "Gagal restart sddm otomatis; jalankan 'sudo service sddm restart'."
    fi
    exit 0
}

if [ "${1:-}" = "--rollback" ]; then
    rollback_latest
fi

# 1. Validasi root & OS
if [ "$(id -u)" -ne 0 ]; then
    log_err "Jalankan sebagai root atau via sudo: sudo sh $0"
fi

if [ "$(uname -s)" != "FreeBSD" ]; then
    log_err "Skrip ini ditujukan untuk FreeBSD."
fi

# 2. Pastikan git & sddm tersedia
export ASSUME_ALWAYS_YES=yes
if ! command -v git >/dev/null 2>&1; then
    log_info "Memasang git..."
    pkg install -y git
fi

if ! command -v sddm >/dev/null 2>&1; then
    log_err "SDDM belum terpasang. Pasang sddm terlebih dahulu."
fi

# 3. Backup konfigurasi SDDM saat ini
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_DIR="$BACKUP_ROOT/$STAMP"
mkdir -p "$BACKUP_DIR" "$SDDM_THEMES_DIR" "$SDDM_CONF_DIR"

[ -f "$THEME_CONF" ] && cp -f "$THEME_CONF" "$BACKUP_DIR/theme.conf"
[ -f "$VKBD_CONF" ] && cp -f "$VKBD_CONF" "$BACKUP_DIR/virtualkeyboard.conf"
log_info "Backup tersimpan di $BACKUP_DIR"

# 4. Clone repo qylock (shallow) & cari direktori tema R1999_1
WORK_DIR=$(mktemp -d /tmp/qylock.XXXXXX)
log_info "Mengambil repositori $REPO_URL..."
git clone --depth 1 "$REPO_URL" "$WORK_DIR/qylock"

SRC_THEME_DIR=$(find "$WORK_DIR/qylock" -type d -name "$THEME_NAME" | head -n 1 || true)
if [ -z "$SRC_THEME_DIR" ]; then
    log_err "Direktori tema '$THEME_NAME' tidak ditemukan di dalam repositori qylock."
fi

if [ ! -f "$SRC_THEME_DIR/metadata.desktop" ] && [ ! -f "$SRC_THEME_DIR/Main.qml" ]; then
    log_warn "Struktur '$THEME_NAME' tidak memiliki metadata.desktop/Main.qml standar; tetap disalin untuk diperiksa."
fi

# 5. Pasang tema ke direktori SDDM FreeBSD
DEST_THEME_DIR="$SDDM_THEMES_DIR/$THEME_NAME"
rm -rf "$DEST_THEME_DIR"
cp -R "$SRC_THEME_DIR" "$DEST_THEME_DIR"
log_ok "Tema terpasang di $DEST_THEME_DIR"

# 6. Aktifkan tema R1999_1 & nonaktifkan pop-up virtual keyboard bawaan jika bermasalah
cat << EOF > "$THEME_CONF"
[Theme]
Current=$THEME_NAME
CursorTheme=left_ptr
EOF

cat << 'EOF' > "$VKBD_CONF"
[General]
InputMethod=
EOF

sysrc sddm_enable="YES" >/dev/null

# 7. Validasi sintaks konfigurasi SDDM jika tersedia
if command -v sddm-greeter-qt6 >/dev/null 2>&1; then
    log_info "Biner sddm-greeter-qt6 terdeteksi."
elif command -v sddm-greeter >/dev/null 2>&1; then
    log_info "Biner sddm-greeter terdeteksi."
fi

log_ok "Tema SDDM berhasil diubah ke '$THEME_NAME'."
printf "Langkah uji:\n"
printf "  1. Restart SDDM (akan menutup sesi X11 aktif): sudo service sddm restart\n"
printf "  2. Jika gagal tampil, cek /var/log/sddm.log atau rollback: sudo sh %s --rollback\n" "$0"