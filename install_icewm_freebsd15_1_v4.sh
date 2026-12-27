#!/bin/sh
# ==============================================================================
# FreeBSD 15.1-RELEASE IceWM Provisioning Script (Hardened v4)
# Shell   : POSIX /bin/sh
# ==============================================================================

set -eu

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

WARN_COUNT=0

log_info()  { printf "${BLUE}[INFO]${NC} %s\n" "$1"; }
log_ok()    { printf "${GREEN}[OK]${NC} %s\n" "$1"; }
log_warn()  { WARN_COUNT=$((WARN_COUNT + 1)); printf "${YELLOW}[WARN]${NC} %s\n" "$1"; }
log_err()   { printf "${RED}[ERROR]${NC} %s\n" "$1" >&2; exit 1; }

# 1. Pre-flight checks
if [ "$(id -u)" -ne 0 ]; then
    log_err "Skrip ini harus dijalankan sebagai root! Jalankan: su - kemudian sh $0"
fi

if [ "$(uname -s)" != "FreeBSD" ]; then
    log_err "Skrip ini dirancang khusus untuk FreeBSD."
fi

OS_REL=$(freebsd-version -u 2>/dev/null || uname -r)
log_info "Sistem terdeteksi: FreeBSD $OS_REL"

log_info "Memeriksa koneksi ke repositori FreeBSD..."
if ! host pkg.freebsd.org >/dev/null 2>&1 && ! ping -c 1 -t 5 pkg.freebsd.org >/dev/null 2>&1; then
    log_err "Gagal menghubungi pkg.freebsd.org."
fi

# Deteksi user non-root
TARGET_USER=""
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    TARGET_USER="$SUDO_USER"
elif [ -n "${DOAS_USER:-}" ] && [ "$DOAS_USER" != "root" ]; then
    TARGET_USER="$DOAS_USER"
else
    TARGET_USER=$(awk -F: '$3 >= 1001 && $3 < 65534 {print $1; exit}' /etc/passwd)
fi

if [ -z "$TARGET_USER" ]; then
    log_warn "Tidak ditemukan user reguler (UID >= 1001)."
    printf "Masukkan nama user non-root: "
    read -r TARGET_USER
    if ! id "$TARGET_USER" >/dev/null 2>&1; then
        log_err "User '$TARGET_USER' tidak ditemukan."
    fi
fi

TARGET_HOME=$(pw usershow "$TARGET_USER" | cut -d: -f9)
[ -d "$TARGET_HOME" ] || log_err "Direktori home $TARGET_HOME tidak ditemukan."
log_ok "Target user: $TARGET_USER ($TARGET_HOME)"

# 2. Optimasi USB SSD & ZFS
LOADER_CONF="/boot/loader.conf"
touch "$LOADER_CONF"
grep -q "kern.cam.boot_delay" "$LOADER_CONF" || {
    printf '\n# Stabilitas USB SSD Enclosure\nkern.cam.boot_delay="10000"\n' >> "$LOADER_CONF"
}
grep -q "hw.usb.no_suspend_wait" "$LOADER_CONF" || {
    printf 'hw.usb.no_suspend_wait="1"\n' >> "$LOADER_CONF"
}
sysrc weekly_trim_enable="YES" >/dev/null 2>&1 || true

ROOT_ZPOOL=$(mount | awk '$3 == "/" && $4 ~ /zfs/ {split($1, a, "/"); print a[1]}')
if [ -n "$ROOT_ZPOOL" ]; then
    if ! zpool set autotrim=on "$ROOT_ZPOOL" 2>/dev/null; then
        log_warn "Gagal mengaktifkan autotrim pada pool '$ROOT_ZPOOL' (cek dukungan fitur pool)."
    fi
fi

# 3. Bootstrap pkg & update katalog
export ASSUME_ALWAYS_YES=yes
if ! pkg -N >/dev/null 2>&1; then
    pkg bootstrap
fi
pkg update

# 4. Deteksi GPU (ambil semua blok vgapci untuk mendeteksi iGPU/dGPU)
GPU_INFO=$(pciconf -lv | awk '/^vgapci[0-9]+/,/^$/' | tr '[:upper:]' '[:lower:]')
GPU_PKG=""
KLD_LIST=""

if echo "$GPU_INFO" | grep -q "intel"; then
    GPU_PKG="drm-kmod"
    KLD_LIST="i915kms"
elif echo "$GPU_INFO" | grep -Eq "amd|ati|radeon"; then
    GPU_PKG="drm-kmod"
    KLD_LIST="amdgpu"
elif echo "$GPU_INFO" | grep -q "nvidia"; then
    GPU_PKG="nvidia-driver"
    KLD_LIST="nvidia-modeset"
elif echo "$GPU_INFO" | grep -q "virtualbox"; then
    GPU_PKG="virtualbox-ose-additions"
elif echo "$GPU_INFO" | grep -q "vmware"; then
    GPU_PKG="xf86-video-vmware"
else
    log_warn "Vendor GPU tidak dikenali secara spesifik; memakai fallback scfb/vesa."
    GPU_PKG="xf86-video-scfb xf86-video-vesa"
fi

# 5. Instalasi paket
PACKAGES="
xorg-minimal
xinit
xauth
xrdb
xsetroot
xrandr
xf86-input-libinput
$GPU_PKG
icewm
dbus
lxterminal
pcmanfm
gvfs
dmenu
feh
picom
scrot
mixertui
dejavu
liberation-fonts-ttf
noto-basic
papirus-icon-theme
doas
"

# shellcheck disable=SC2086
pkg install -y $PACKAGES

if pkg repos | grep -q "FreeBSD-ports-kmods"; then
    if [ "$GPU_PKG" = "drm-kmod" ]; then
        pkg install -y -r FreeBSD-ports-kmods drm-612-kmod gpu-firmware-kmod 2>/dev/null || \
            log_warn "Paket drm-612-kmod/gpu-firmware-kmod tidak tersedia di repo kmods; memakai drm-kmod bawaan."
    elif [ "$GPU_PKG" = "nvidia-driver" ]; then
        pkg install -y -r FreeBSD-ports-kmods nvidia-driver 2>/dev/null || \
            log_warn "Sinkronisasi nvidia-driver dari repo kmods dilewati."
    fi
fi

for BIN in Xorg startx icewm-session dbus-launch lxterminal pcmanfm dmenu_run; do
    command -v "$BIN" >/dev/null 2>&1 || log_err "Biner '$BIN' tidak ditemukan setelah instalasi."
done

# 6. Konfigurasi grup, doas, rc.conf, fstab, sysctl
pw groupmod video -m "$TARGET_USER" || log_warn "Gagal menambahkan $TARGET_USER ke grup video."
pw groupmod wheel -m "$TARGET_USER" || log_warn "Gagal menambahkan $TARGET_USER ke grup wheel."

mkdir -p /usr/local/etc
if [ ! -f /usr/local/etc/doas.conf ]; then
    printf "permit persist :wheel\n" > /usr/local/etc/doas.conf
    chmod 0400 /usr/local/etc/doas.conf
fi

sysrc dbus_enable="YES"

if [ -n "$KLD_LIST" ]; then
    CURRENT_KLD=$(sysrc -n kld_list 2>/dev/null || echo "")
    for MOD in $KLD_LIST; do
        case " $CURRENT_KLD " in
            *" $MOD "*) ;;
            *)
                if [ -z "$CURRENT_KLD" ]; then
                    CURRENT_KLD="$MOD"
                else
                    CURRENT_KLD="$CURRENT_KLD $MOD"
                fi
                ;;
        esac
    done
    sysrc kld_list="$CURRENT_KLD"
fi

if [ "$GPU_PKG" = "virtualbox-ose-additions" ]; then
    sysrc vboxguest_enable="YES"
    sysrc vboxservice_enable="YES"
fi

if ! grep -q "^proc[[:space:]]" /etc/fstab; then
    printf "proc\t\t/proc\t\tprocfs\trw\t\t0\t0\n" >> /etc/fstab
    mount /proc 2>/dev/null || log_warn "Gagal mount /proc sekarang; akan dicoba saat boot."
fi

if ! grep -q "kern.ipc.shm_allow_removed" /etc/sysctl.conf 2>/dev/null; then
    cat << 'EOF' >> /etc/sysctl.conf

# Optimasi Desktop X11 / IceWM (FreeBSD 15.1)
kern.ipc.shm_allow_removed=1
kern.sched.preempt_thresh=224
EOF
fi

# 7. Konfigurasi IceWM untuk user
ICEWM_DIR="$TARGET_HOME/.icewm"
mkdir -p "$ICEWM_DIR" "$TARGET_HOME/Pictures/Wallpapers"

cat << 'EOF' > "$TARGET_HOME/.xinitrc"
#!/bin/sh
[ -f "$HOME/.Xresources" ] && xrdb -merge "$HOME/.Xresources"
command -v xsetroot >/dev/null 2>&1 && xsetroot -cursor_name left_ptr

if command -v dbus-launch >/dev/null 2>&1; then
    exec dbus-launch --exit-with-session icewm-session
else
    exec icewm-session
fi
EOF
chmod +x "$TARGET_HOME/.xinitrc"

cat << 'EOF' > "$TARGET_HOME/.Xresources"
Xft.dpi: 96
Xft.antialias: true
Xft.hinting: true
Xft.rgba: rgb
Xft.hintstyle: hintslight
EOF

cat << 'EOF' > "$ICEWM_DIR/startup"
#!/bin/sh
if command -v picom >/dev/null 2>&1; then
    picom --backend xrender --vsync -b >/dev/null 2>&1 || true
fi
command -v xsetroot >/dev/null 2>&1 && xsetroot -solid "#1e222a" &
command -v pcmanfm >/dev/null 2>&1 && pcmanfm -d &
EOF
chmod +x "$ICEWM_DIR/startup"

cat << 'EOF' > "$ICEWM_DIR/preferences"
TaskBarAtTop=0
TaskBarShowClock=1
TaskBarShowAPMStatus=0
TaskBarShowMailboxStatus=0
TaskBarShowWorkspaces=1
TaskBarDoubleHeight=0
ShowTaskBar=1
IconPath="/usr/local/share/icons/Papirus/16x16/apps:/usr/local/share/icons/Papirus/16x16/places:/usr/local/share/icons/Papirus/16x16/devices"
ClickToFocus=1
FocusOnAppRaise=1
OpaqueMove=1
OpaqueResize=1
SmartPlacement=1
ShowMoveSizeStatus=1
TimeFormat="%H:%M  %d-%m-%Y"
TerminalCommand="lxterminal"
EOF

cat << 'EOF' > "$ICEWM_DIR/keys"
key "Super+Return"         lxterminal
key "Alt+Ctrl+t"           lxterminal
key "Super+d"              dmenu_run -fn "DejaVu Sans Mono-10" -nb "#1e222a" -nf "#abb2bf" -sb "#61afef" -sf "#1e222a"
key "Super+e"              pcmanfm
key "Print"                sh -c 'scrot "%Y-%m-%d_%H-%M-%S_scrot.png" -e "mv \$f \"$HOME/Pictures/\""'
key "XF86AudioRaiseVolume" sh -c 'mixer vol=+5 2>/dev/null || mixer vol=+5% 2>/dev/null || true'
key "XF86AudioLowerVolume" sh -c 'mixer vol=-5 2>/dev/null || mixer vol=-5% 2>/dev/null || true'
key "XF86AudioMute"        sh -c 'mixer vol=0 2>/dev/null || true'
EOF

cat << 'EOF' > "$ICEWM_DIR/menu"
prog "Terminal (LXTerminal)" utilities-terminal lxterminal
prog "File Manager (PCManFM)" system-file-manager pcmanfm
prog "App Launcher (dmenu)" system-run dmenu_run
separator
menu "Sistem & Utilitas" preferences-system {
    prog "Audio Mixer" audio-volume-high lxterminal -e mixertui
    prog "Monitor Proses (top)" utilities-system-monitor lxterminal -e top
    prog "Konfigurasi Xrandr" video-display lxterminal -e xrandr
}
separator
menu "Sesi & Daya" system-shutdown {
    restart "Restart IceWM" view-refresh icewm --restart
    prog "Logout" system-log-out killall icewm-session
    prog "Reboot Sistem" system-reboot doas reboot
    prog "Matikan Sistem" system-shutdown doas poweroff
}
EOF

cat << 'EOF' > "$ICEWM_DIR/toolbar"
prog "Terminal" utilities-terminal lxterminal
prog "File Manager" system-file-manager pcmanfm
EOF

TARGET_GROUP=$(id -gn "$TARGET_USER")
chown -R "$TARGET_USER:$TARGET_GROUP" "$TARGET_HOME/.xinitrc" "$TARGET_HOME/.Xresources" "$ICEWM_DIR" "$TARGET_HOME/Pictures"

# 8. Pembersihan cache
pkg clean -ay

if [ "$WARN_COUNT" -eq 0 ]; then
    log_ok "Selesai untuk user '$TARGET_USER' tanpa peringatan. Silakan reboot lalu jalankan startx."
else
    log_warn "Selesai untuk user '$TARGET_USER' dengan $WARN_COUNT peringatan. Periksa log di atas sebelum reboot."
fi