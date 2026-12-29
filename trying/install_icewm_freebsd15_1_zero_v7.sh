#!/bin/sh
# ==============================================================================
# FreeBSD 15.1-RELEASE IceWM Provisioning Script (v7 - jgmenu + Full Tray/GUI)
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
        log_warn "Gagal mengaktifkan autotrim pada pool '$ROOT_ZPOOL'."
    fi
fi

# 3. Bootstrap pkg & update katalog
export ASSUME_ALWAYS_YES=yes
if ! pkg -N >/dev/null 2>&1; then
    pkg bootstrap
fi
pkg update

# 4. Deteksi GPU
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

# 5. Instalasi paket inti (wajib)
CORE_PACKAGES="
xorg-minimal
xinit
xauth
xrdb
xsetroot
xrandr
xf86-input-libinput
$GPU_PKG
sddm
icewm
dbus
lxterminal
pcmanfm
gvfs
jgmenu
feh
picom
scrot
yad
arandr
lxtask
dejavu
liberation-fonts-ttf
noto-basic
papirus-icon-theme
sudo
"

# shellcheck disable=SC2086
pkg install -y $CORE_PACKAGES

# 5b. Instalasi paket tambahan (divalidasi satu per satu agar tidak menggagalkan seluruh skrip)
EXTRA_PACKAGES="
lxappearance
qt5ct
qt6ct
gtk-arc-themes
networkmgr
volumeicon
dunst
cbatticon
"

for PKG in $EXTRA_PACKAGES; do
    if pkg install -y "$PKG" 2>/dev/null; then
        log_ok "Paket tambahan terpasang: $PKG"
    else
        log_warn "Paket tambahan '$PKG' gagal dipasang atau tidak tersedia di repositori aktif."
    fi
done

if pkg repos | grep -q "FreeBSD-ports-kmods"; then
    if [ "$GPU_PKG" = "drm-kmod" ]; then
        pkg install -y -r FreeBSD-ports-kmods drm-612-kmod gpu-firmware-kmod 2>/dev/null || \
            log_warn "Sinkronisasi drm-612-kmod/gpu-firmware-kmod dilewati; memakai drm-kmod bawaan."
    elif [ "$GPU_PKG" = "nvidia-driver" ]; then
        pkg install -y -r FreeBSD-ports-kmods nvidia-driver 2>/dev/null || \
            log_warn "Sinkronisasi nvidia-driver dari repo kmods dilewati."
    fi
fi

for BIN in Xorg icewm-session sddm lxterminal pcmanfm jgmenu yad arandr lxtask sudo; do
    command -v "$BIN" >/dev/null 2>&1 || log_err "Biner wajib '$BIN' tidak ditemukan setelah instalasi."
done

# 6. Grup, sudoers, rc.conf, fstab, sysctl
pw groupmod video -m "$TARGET_USER" || log_warn "Gagal menambahkan $TARGET_USER ke grup video."
pw groupmod wheel -m "$TARGET_USER" || log_warn "Gagal menambahkan $TARGET_USER ke grup wheel."

mkdir -p /usr/local/etc/sudoers.d
SUDOERS_FILE="/usr/local/etc/sudoers.d/wheel-icewm"
cat << 'EOF' > "$SUDOERS_FILE"
%wheel ALL=(ALL:ALL) ALL
%wheel ALL=(root) NOPASSWD: /sbin/ifconfig, /usr/sbin/service, /usr/sbin/wpa_cli, /sbin/dhclient, /usr/bin/tee
EOF
chmod 0440 "$SUDOERS_FILE"
if command -v visudo >/dev/null 2>&1; then
    if ! visudo -cf "$SUDOERS_FILE" >/dev/null 2>&1; then
        rm -f "$SUDOERS_FILE"
        log_err "Validasi sudoers gagal; file dihapus demi keamanan."
    fi
fi

sysrc dbus_enable="YES"
sysrc sddm_enable="YES"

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

# 7. Tema Gelap Minimalis SDDM (ringan, QML lokal)
SDDM_THEME_DIR="/usr/local/share/sddm/themes/icewm-dark"
mkdir -p "$SDDM_THEME_DIR"

cat << 'EOF' > "$SDDM_THEME_DIR/metadata.desktop"
[SddmGreeterTheme]
Name=IceWM Dark
Description=Minimal dark theme for FreeBSD IceWM
Author=Local
Module=Main.qml
Type=sddm-theme
Version=1.0
EOF

cat << 'EOF' > "$SDDM_THEME_DIR/Main.qml"
import QtQuick 2.15
import QtQuick.Controls 2.15

Rectangle {
    width: 1280
    height: 720
    color: "#141820"

    Column {
        anchors.centerIn: parent
        spacing: 12
        width: 320

        Label {
            text: "FreeBSD 15.1 · IceWM"
            color: "#e6edf3"
            font.pixelSize: 22
            anchors.horizontalCenter: parent.horizontalCenter
        }

        TextField {
            id: userField
            width: parent.width
            placeholderText: "Username"
            text: userModel.lastUser || ""
            color: "#e6edf3"
            background: Rectangle { color: "#1e2430"; radius: 6; border.color: "#334155" }
        }

        TextField {
            id: passField
            width: parent.width
            placeholderText: "Password"
            echoMode: TextInput.Password
            color: "#e6edf3"
            background: Rectangle { color: "#1e2430"; radius: 6; border.color: "#334155" }
            onAccepted: sddm.login(userField.text, passField.text, sessionBox.currentIndex)
        }

        ComboBox {
            id: sessionBox
            width: parent.width
            model: sessionModel
            textRole: "name"
        }

        Button {
            width: parent.width
            text: "Login"
            onClicked: sddm.login(userField.text, passField.text, sessionBox.currentIndex)
        }

        Label {
            id: statusLabel
            color: "#f87171"
            font.pixelSize: 12
            anchors.horizontalCenter: parent.horizontalCenter
        }
    }

    Connections {
        target: sddm
        function onLoginFailed() { statusLabel.text = "Login gagal" }
    }
}
EOF

mkdir -p /usr/local/etc/sddm.conf.d
cat << 'EOF' > /usr/local/etc/sddm.conf.d/theme.conf
[Theme]
Current=icewm-dark
CursorTheme=left_ptr
EOF

# 8. Modul UI Berbasis GUI (yad)
BIN_DIR="$TARGET_HOME/.local/bin"
mkdir -p "$BIN_DIR"

# 8a. UI Wi-Fi & LAN Manager
cat << 'EOF' > "$BIN_DIR/net-ui"
#!/bin/sh
set -eu

if command -v networkmgr >/dev/null 2>&1; then
    exec networkmgr
fi

WIFI_IF=$(ifconfig -l | tr ' ' '\n' | grep -E '^(wlan|iwn|iwm|rtw)[0-9]+' | head -n 1 || true)
ETH_IF=$(ifconfig -l | tr ' ' '\n' | grep -E '^(em|igb|re|bce|msk|alc|ue)[0-9]+' | head -n 1 || true)

STATUS_WIFI="Tidak ada"
STATUS_ETH="Tidak ada"
[ -n "$WIFI_IF" ] && { if ifconfig "$WIFI_IF" | grep -q "status: associated"; then STATUS_WIFI="Terhubung"; else STATUS_WIFI="Terputus"; fi; }
[ -n "$ETH_IF" ] && { if ifconfig "$ETH_IF" | grep -q "status: active"; then STATUS_ETH="Aktif"; else STATUS_ETH="Nonaktif"; fi; }

ACTION=$(yad --title="Network Manager (Wi-Fi & LAN)" \
    --width=420 --height=260 --center \
    --list --radiolist --column="Pilih" --column="Aksi" \
    --text="Wi-Fi (${WIFI_IF:-none}): <b>$STATUS_WIFI</b>  |  LAN (${ETH_IF:-none}): <b>$STATUS_ETH</b>" \
    TRUE  "Wi-Fi: Scan & Hubungkan" \
    FALSE "Wi-Fi: Nyalakan / Matikan" \
    FALSE "LAN: Nyalakan / Matikan" \
    FALSE "Restart Layanan Jaringan" \
    --button="Batal:1" --button="Jalankan:0" 2>/dev/null | cut -d'|' -f2 || true)

case "${ACTION:-}" in
    "Wi-Fi: Scan & Hubungkan")
        [ -z "$WIFI_IF" ] && { yad --error --text="Interface Wi-Fi tidak ditemukan." --center; exit 0; }
        sudo ifconfig "$WIFI_IF" up >/dev/null 2>&1 || true
        SSIDS=$(sudo ifconfig "$WIFI_IF" list scan 2>/dev/null | awk 'NR>1 && $1!="" {print $1}' | sort -u | head -n 20)
        if [ -z "$SSIDS" ]; then
            yad --info --text="Tidak ada SSID terdeteksi." --center
            exit 0
        fi
        PICK_SSID=$(printf "%s\n" "$SSIDS" | yad --list --title="Pilih Wi-Fi" --width=360 --height=300 --center --column="SSID" 2>/dev/null | cut -d'|' -f1 || true)
        [ -z "${PICK_SSID:-}" ] && exit 0
        PASS=$(yad --entry --hide-text --title="Password Wi-Fi" --text="Password untuk <b>$PICK_SSID</b>:" --center 2>/dev/null || true)
        if [ -n "$PASS" ]; then
            printf 'network={\n\tssid="%s"\n\tpsk="%s"\n}\n' "$PICK_SSID" "$PASS" | sudo tee -a /etc/wpa_supplicant.conf >/dev/null
        else
            printf 'network={\n\tssid="%s"\n\tkey_mgmt=NONE\n}\n' "$PICK_SSID" | sudo tee -a /etc/wpa_supplicant.conf >/dev/null
        fi
        sudo service netif restart >/dev/null 2>&1 || true
        sudo dhclient "$WIFI_IF" >/dev/null 2>&1 || true
        yad --info --text="Konfigurasi Wi-Fi '$PICK_SSID' selesai diterapkan." --center
        ;;
    "Wi-Fi: Nyalakan / Matikan")
        [ -z "$WIFI_IF" ] && { yad --error --text="Interface Wi-Fi tidak ditemukan." --center; exit 0; }
        if ifconfig "$WIFI_IF" | grep -q "UP"; then
            sudo ifconfig "$WIFI_IF" down
        else
            sudo ifconfig "$WIFI_IF" up
        fi
        ;;
    "LAN: Nyalakan / Matikan")
        [ -z "$ETH_IF" ] && { yad --error --text="Interface LAN tidak ditemukan." --center; exit 0; }
        if ifconfig "$ETH_IF" | grep -q "active"; then
            sudo ifconfig "$ETH_IF" down
        else
            sudo ifconfig "$ETH_IF" up
            sudo dhclient "$ETH_IF" >/dev/null 2>&1 || true
        fi
        ;;
    "Restart Layanan Jaringan")
        sudo service netif restart >/dev/null 2>&1 || true
        yad --info --text="Layanan jaringan sudah di-restart." --center
        ;;
esac
EOF
chmod +x "$BIN_DIR/net-ui"

# 8b. UI Brightness Slider
cat << 'EOF' > "$BIN_DIR/brightness-ui"
#!/bin/sh
set -eu

STEP="${1:-}"

set_backlight_pct() {
    PCT="$1"
    [ "$PCT" -lt 5 ] && PCT=5
    [ "$PCT" -gt 100 ] && PCT=100
    VAL=$(awk "BEGIN {printf \"%.2f\", $PCT / 100}")
    if command -v backlight >/dev/null 2>&1; then
        backlight "$PCT" >/dev/null 2>&1 || true
    elif command -v xrandr >/dev/null 2>&1; then
        OUT=$(xrandr --query | awk '/ connected / {print $1; exit}')
        [ -n "$OUT" ] && xrandr --output "$OUT" --brightness "$VAL" >/dev/null 2>&1 || true
    fi
}

get_pct() {
    if command -v backlight >/dev/null 2>&1; then
        backlight 2>/dev/null | awk '{print int($1)}' || echo 70
    else
        echo 70
    fi
}

CUR=$(get_pct)
case "$STEP" in
    up)   set_backlight_pct "$((CUR + 10))"; exit 0 ;;
    down) set_backlight_pct "$((CUR - 10))"; exit 0 ;;
esac

NEW_VAL=$(yad --scale --title="Brightness" --text="Atur kecerahan layar (%):" \
    --min-value=5 --max-value=100 --value="$CUR" --step=5 --width=360 --center \
    --button="Tutup:1" --button="Terapkan:0" 2>/dev/null || true)

[ -n "${NEW_VAL:-}" ] && set_backlight_pct "$NEW_VAL"
EOF
chmod +x "$BIN_DIR/brightness-ui"

# 8c. UI Volume Slider
cat << 'EOF' > "$BIN_DIR/volume-ui"
#!/bin/sh
set -eu

CUR=$(mixer vol 2>/dev/null | grep -oE '[0-9]+' | head -n 1 || echo 50)
NEW_VOL=$(yad --scale --title="Volume Audio" --text="Atur volume utama (%):" \
    --min-value=0 --max-value=100 --value="$CUR" --step=5 --width=360 --center \
    --button="Mute:2" --button="Tutup:1" --button="Terapkan:0" 2>/dev/null) || RC=$?
RC="${RC:-0}"

if [ "$RC" -eq 2 ]; then
    mixer vol=0 >/dev/null 2>&1 || true
elif [ "$RC" -eq 0 ] && [ -n "${NEW_VOL:-}" ]; then
    mixer "vol=${NEW_VOL}" >/dev/null 2>&1 || mixer "vol=${NEW_VOL}%" >/dev/null 2>&1 || true
fi
EOF
chmod +x "$BIN_DIR/volume-ui"

# 8d. Desktop Control Center
cat << 'EOF' > "$BIN_DIR/desktop-settings"
#!/bin/sh
set -eu

SEL=$(yad --title="Control Center" --width=400 --height=330 --center \
    --list --column="Modul" --column="Keterangan" \
    "Wi-Fi & LAN"   "Kelola koneksi jaringan" \
    "Brightness"    "Atur kecerahan layar" \
    "Volume Audio"  "Atur volume & mute" \
    "Display"       "Resolusi & posisi monitor (ARandR)" \
    "GTK Theme"     "Tema GTK, ikon & font (LXAppearance)" \
    "Qt5 Settings"  "Tema aplikasi Qt5 (qt5ct)" \
    "Qt6 Settings"  "Tema aplikasi Qt6 (qt6ct)" \
    "Task Manager"  "Monitor CPU & RAM (LXTask)" \
    --button="Tutup:1" --button="Buka:0" 2>/dev/null | cut -d'|' -f1 || true)

case "${SEL:-}" in
    "Wi-Fi & LAN")  exec "$HOME/.local/bin/net-ui" ;;
    "Brightness")   exec "$HOME/.local/bin/brightness-ui" ;;
    "Volume Audio") exec "$HOME/.local/bin/volume-ui" ;;
    "Display")      exec arandr ;;
    "GTK Theme")    command -v lxappearance >/dev/null 2>&1 && exec lxappearance ;;
    "Qt5 Settings") command -v qt5ct >/dev/null 2>&1 && exec qt5ct ;;
    "Qt6 Settings") command -v qt6ct >/dev/null 2>&1 && exec qt6ct ;;
    "Task Manager") exec lxtask ;;
esac
EOF
chmod +x "$BIN_DIR/desktop-settings"

# 9. Konfigurasi jgmenu (pengganti dmenu)
JGMENU_DIR="$TARGET_HOME/.config/jgmenu"
mkdir -p "$JGMENU_DIR"

cat << 'EOF' > "$JGMENU_DIR/jgmenurc"
stay_alive           = 0
hide_on_startup      = 0
csv_cmd              = apps
tint2_look           = 0
position_mode        = pointer
menu_width           = 220
menu_padding_top     = 8
menu_padding_right   = 8
menu_padding_bottom  = 8
menu_padding_left    = 8
menu_radius          = 6
item_height          = 28
font                 = DejaVu Sans 10
color_menu_bg        = #0f172a 95
color_menu_border    = #334155 100
color_norm_fg        = #e2e8f0 100
color_sel_bg         = #3b82f6 100
color_sel_fg         = #f8fafc 100
color_sep_fg         = #334155 100
EOF

# 10. Konfigurasi IceWM & Custom Dark Theme
ICEWM_DIR="$TARGET_HOME/.icewm"
THEME_DIR="$ICEWM_DIR/themes/DarkNordLite"
mkdir -p "$THEME_DIR" "$TARGET_HOME/Pictures/Wallpapers"

cat << 'EOF' > "$THEME_DIR/default.theme"
ThemeDescription="Minimal Dark Theme for IceWM"
ThemeAuthor="Local"

ColorActiveBorder="#3b82f6"
ColorNormalBorder="#1f2937"
ColorActiveTitleBar="#1e293b"
ColorNormalTitleBar="#0f172a"
ColorActiveTitleText="#f8fafc"
ColorNormalTitleText="#94a3b8"
ColorDefaultTaskBar="#0f172a"
ColorNormalButton="#1e293b"
ColorActiveButton="#334155"
ColorNormalWorkspaceButtonText="#94a3b8"
ColorActiveWorkspaceButtonText="#f8fafc"
ColorClock="#e2e8f0"
ColorClockBackground="#0f172a"
EOF

printf 'theme="DarkNordLite/default.theme"\n' > "$ICEWM_DIR/theme"

cat << 'EOF' > "$TARGET_HOME/.xinitrc"
#!/bin/sh
export QT_QPA_PLATFORMTHEME=qt5ct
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
export QT_QPA_PLATFORMTHEME=qt5ct
if command -v picom >/dev/null 2>&1; then
    picom --backend xrender --vsync -b >/dev/null 2>&1 || true
fi
command -v xsetroot >/dev/null 2>&1 && xsetroot -solid "#0f172a" &
command -v pcmanfm >/dev/null 2>&1 && pcmanfm -d &
command -v dunst >/dev/null 2>&1 && dunst &
command -v volumeicon >/dev/null 2>&1 && volumeicon &
command -v cbatticon >/dev/null 2>&1 && cbatticon &
command -v networkmgr >/dev/null 2>&1 && networkmgr &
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
key "Super+Return"          lxterminal
key "Alt+Ctrl+t"            lxterminal
key "Super+d"               jgmenu_run
key "Super+e"               pcmanfm
key "Super+s"               sh -c "$HOME/.local/bin/desktop-settings"
key "Super+n"               sh -c "$HOME/.local/bin/net-ui"
key "Super+b"               sh -c "$HOME/.local/bin/brightness-ui"
key "Super+v"               sh -c "$HOME/.local/bin/volume-ui"
key "XF86MonBrightnessUp"   sh -c "$HOME/.local/bin/brightness-ui up"
key "XF86MonBrightnessDown" sh -c "$HOME/.local/bin/brightness-ui down"
key "Print"                 sh -c 'scrot "%Y-%m-%d_%H-%M-%S_scrot.png" -e "mv \$f \"$HOME/Pictures/\""'
key "XF86AudioRaiseVolume"  sh -c 'mixer vol=+5 2>/dev/null || mixer vol=+5% 2>/dev/null || true'
key "XF86AudioLowerVolume"  sh -c 'mixer vol=-5 2>/dev/null || mixer vol=-5% 2>/dev/null || true'
key "XF86AudioMute"         sh -c 'mixer vol=0 2>/dev/null || true'
EOF

cat << 'EOF' > "$ICEWM_DIR/menu"
prog "App Menu (jgmenu)" system-run jgmenu_run
prog "Control Center" preferences-system sh -c "$HOME/.local/bin/desktop-settings"
prog "File Manager (PCManFM)" system-file-manager pcmanfm
prog "Terminal (LXTerminal)" utilities-terminal lxterminal
separator
menu "Pengaturan UI" preferences-desktop {
    prog "Wi-Fi & LAN" network-workgroup sh -c "$HOME/.local/bin/net-ui"
    prog "Brightness" display-brightness sh -c "$HOME/.local/bin/brightness-ui"
    prog "Volume Audio" audio-volume-high sh -c "$HOME/.local/bin/volume-ui"
    prog "Display (ARandR)" video-display arandr
    prog "GTK Theme (LXAppearance)" preferences-desktop-theme lxappearance
    prog "Qt5 Settings (qt5ct)" preferences-desktop-theme qt5ct
    prog "Qt6 Settings (qt6ct)" preferences-desktop-theme qt6ct
    prog "Task Manager (LXTask)" utilities-system-monitor lxtask
}
separator
menu "Sesi & Daya" system-shutdown {
    restart "Restart IceWM" view-refresh icewm --restart
    prog "Logout" system-log-out killall icewm-session
    prog "Reboot Sistem" system-reboot sudo reboot
    prog "Matikan Sistem" system-shutdown sudo poweroff
}
EOF

cat << 'EOF' > "$ICEWM_DIR/toolbar"
prog "Menu" system-run jgmenu_run
prog "Settings" preferences-system sh -c "$HOME/.local/bin/desktop-settings"
prog "Wi-Fi/LAN" network-workgroup sh -c "$HOME/.local/bin/net-ui"
prog "Brightness" display-brightness sh -c "$HOME/.local/bin/brightness-ui"
prog "Volume" audio-volume-high sh -c "$HOME/.local/bin/volume-ui"
prog "Files" system-file-manager pcmanfm
prog "Terminal" utilities-terminal lxterminal
EOF

TARGET_GROUP=$(id -gn "$TARGET_USER")
chown -R "$TARGET_USER:$TARGET_GROUP" "$TARGET_HOME/.xinitrc" "$TARGET_HOME/.Xresources" "$ICEWM_DIR" "$TARGET_HOME/Pictures" "$BIN_DIR" "$TARGET_HOME/.config"

# 11. Pembersihan cache
pkg clean -ay

if [ "$WARN_COUNT" -eq 0 ]; then
    log_ok "Selesai untuk user '$TARGET_USER' (v7: jgmenu + GUI/tray lengkap). Silakan reboot."
else
    log_warn "Selesai untuk user '$TARGET_USER' dengan $WARN_COUNT peringatan. Cek log di atas sebelum reboot."
fi