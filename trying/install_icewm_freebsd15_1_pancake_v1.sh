#!/bin/sh
# ==============================================================================
# ShinraOS (FreeBSD 15.1) - Automated Lightweight IceWM + SDDM Installer
# Hardware: Orico Transparent USB Enclosure + Midasforce SSD 128GB
# Stack: IceWM (Dark Modern) + SDDM + Falkon + lxappearance + jgmenu
# ==============================================================================

set -eu

GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log_info() { printf "${BLUE}[INFO]${NC} %s\n" "$1"; }
log_ok()   { printf "${GREEN}[OK]${NC} %s\n" "$1"; }
log_warn() { printf "${YELLOW}[WARN]${NC} %s\n" "$1"; }
log_err()  { printf "${RED}[ERROR]${NC} %s\n" "$1"; exit 1; }

# 1. Verifikasi Root Access
if [ "$(id -u)" -ne 0 ]; then
    log_err "Script ini harus dijalankan sebagai root! Gunakan 'su -' terlebih dahulu."
fi

# 2. Input Username Non-Root
printf "Masukkan username pengguna ShinraOS (harus sudah ada): "
read -r TARGET_USER

if ! id "$TARGET_USER" >/dev/null 2>&1; then
    log_err "User '$TARGET_USER' tidak ditemukan. Buat user terlebih dahulu dengan 'adduser'."
fi

USER_HOME=$(eval echo "~$TARGET_USER")
log_info "Memulai instalasi ShinraOS untuk user: $TARGET_USER ($USER_HOME)..."

# 3. Optimasi Enclosure Orico USB + SSD Midasforce 128GB
log_info "Menerapkan optimasi USB SSD..."
if ! grep -q "kern.cam.boot_delay" /boot/loader.conf 2>/dev/null; then
    echo 'kern.cam.boot_delay="10000"' >> /boot/loader.conf
    log_ok "Menambahkan boot delay untuk enclosure USB."
fi

if ! grep -q "vfs.usermount=1" /etc/sysctl.conf 2>/dev/null; then
    echo "vfs.usermount=1" >> /etc/sysctl.conf
fi

# 4. Update & Bootstrap PKG
log_info "Memperbarui repositori paket FreeBSD..."
env ASSUME_ALWAYS_YES=YES pkg bootstrap -f || true
pkg update -f || log_err "Gagal memperbarui repositori pkg. Periksa koneksi internet Anda."

# 5. Instalasi Paket
log_info "Menginstal Xorg, IceWM, SDDM, Falkon, lxappearance, jgmenu & Dark Theme..."
PACKAGES="
xorg-minimal
xauth
xrandr
xsetroot
icewm
sddm
falkon
pcmanfm
xfce4-terminal
lxappearance
jgmenu
networkmgr
mixertui
dunst
libnotify
picom
gtk-arc-theme
papirus-icon-theme
noto-basic
noto-emoji
gvfs
fusefs-exfat
fusefs-ntfs
sudo
"

for p in $PACKAGES; do
    if pkg install -y "$p"; then
        log_ok "Terinstal: $p"
    else
        log_warn "Paket '$p' gagal/tidak tersedia di repo saat ini, melanjutkan..."
    fi
done

# 6. Konfigurasi Layanan Sistem (rc.conf) & Grup User
log_info "Mengaktifkan layanan DBus, SDDM, dan modul sistem..."
sysrc dbus_enable="YES"
sysrc sddm_enable="YES"
sysrc moused_enable="YES"
sysrc kld_list+="fusefs"

pw groupmod video -m "$TARGET_USER" || true
pw groupmod wheel -m "$TARGET_USER" || true

# 7. Pastikan SDDM Mengenali Sesi IceWM & Buat Folder Konfigurasi Kustom SDDM
log_info "Menyiapkan integrasi SDDM & IceWM..."
mkdir -p /usr/local/share/xsessions
if [ ! -f /usr/local/share/xsessions/icewm-session.desktop ]; then
    cat << 'EOF' > /usr/local/share/xsessions/icewm-session.desktop
[Desktop Entry]
Encoding=UTF-8
Name=IceWM (ShinraOS)
Comment=Lightweight Modern Dark Desktop
Exec=icewm-session
Icon=icewm
Type=Application
EOF
    log_ok "Membuat session entry IceWM untuk SDDM."
fi

mkdir -p /usr/local/etc/sddm.conf.d
cat << 'EOF' > /usr/local/etc/sddm.conf.d/10-shinraos.conf
[Theme]
# Ganti nilai di bawah ini jika nanti Anda memasang tema SDDM kustom
Current=maldives

[General]
Numlock=on
EOF

# 8. Konfigurasi IceWM (Dark Theme Modern & Menu Ramah Awam)
log_info "Membangun konfigurasi IceWM Dark Mode untuk $TARGET_USER..."
ICEWM_DIR="$USER_HOME/.icewm"
mkdir -p "$ICEWM_DIR"

cat << 'EOF' > "$ICEWM_DIR/theme"
Theme="CrystalBlue/default.theme"
EOF

cat << 'EOF' > "$ICEWM_DIR/preferences"
# Taskbar di bawah, 1 baris, mudah dipahami
TaskBarAtTop=0
TaskBarShowClock=1
TaskBarClockLeds=0
TaskBarShowShowDesktopButton=1
TaskBarShowWorkspaces=0
TaskBarShowWindowListMenu=0
TaskBarShowMailboxStatus=0
TaskBarShowAPMStatus=0
TaskBarShowCPUStatus=0
TaskBarShowNetStatus=0
TaskBarShowMEMStatus=0

# Format Jam 24 Jam
TimeFormat="%H:%M"
DateFormat="%d %b %Y"

# Font Modern
TitleFontNameXft="Noto Sans:size=10:bold"
MenuFontNameXft="Noto Sans:size=10"
StatusFontNameXft="Noto Sans:size=9"
QuickSwitchFontNameXft="Noto Sans:size=10"
NormalButtonFontNameXft="Noto Sans:size=10"
ActiveButtonFontNameXft="Noto Sans:size=10:bold"
NormalTaskBarFontNameXft="Noto Sans:size=10"
ActiveTaskBarFontNameXft="Noto Sans:size=10:bold"

# Warna Dark Mode Konsisten (Nord / Dark Grey)
ColorNormalBorder="rgb:2E/34/40"
ColorActiveBorder="rgb:88/C0/D0"
ColorNormalTitleBar="rgb:2E/34/40"
ColorActiveTitleBar="rgb:3B/42/52"
ColorNormalTitleBarText="rgb:D8/DE/E9"
ColorActiveTitleBarText="rgb:EC/EF/F4"
ColorNormalMenu="rgb:2E/34/40"
ColorActiveMenuItem="rgb:4C/56/6A"
ColorNormalMenuItemText="rgb:EC/EF/F4"
ColorActiveMenuItemText="rgb:88/C0/D0"
ColorDefaultTaskBar="rgb:2E/34/40"
ColorNormalTaskBarApp="rgb:3B/42/52"
ColorActiveTaskBarApp="rgb:4C/56/6A"
ColorNormalTaskBarAppText="rgb:D8/DE/E9"
ColorActiveTaskBarAppText="rgb:88/C0/D0"

OpaqueMove=1
OpaqueResize=1
ClickToFocus=1
RaiseOnClickClient=1
DesktopBackgroundColor="rgb:1E/22/2A"
EOF

# Menu Start Sederhana dengan Falkon, jgmenu, dan lxappearance
cat << 'EOF' > "$ICEWM_DIR/menu"
prog "Menu Aplikasi Modern (jgmenu)" start-here jgmenu_run
separator
prog "Browser Internet (Falkon)" falkon falkon
prog "File Manager (Folder)" folder pcmanfm
prog "Terminal" utilities-terminal xfce4-terminal
separator
menu "Pengaturan & Kustomisasi" preferences-desktop {
    prog "Ganti Tema, Ikon & Font" preferences-desktop-theme lxappearance
    prog "Pengaturan Jaringan (WiFi)" network-wireless networkmgr
    prog "Pengaturan Suara (Volume)" audio-volume-high xfce4-terminal -e mixertui
}
menu "Sistem ShinraOS" preferences-system {
    prog "Kunci Layar" system-lock-screen xlock
    restart "Restart Tampilan (IceWM)" view-refresh icewm --restart
    prog "Matikan Komputer (Shutdown)" system-shutdown xfce4-terminal -e "sudo shutdown -p now"
    prog "Restart Komputer (Reboot)" system-reboot xfce4-terminal -e "sudo shutdown -r now"
}
EOF

# Quick Launch Toolbar
cat << 'EOF' > "$ICEWM_DIR/toolbar"
prog "Menu" start-here jgmenu_run
prog "Falkon" falkon falkon
prog "Files" folder pcmanfm
prog "Terminal" utilities-terminal xfce4-terminal
prog "Tampilan" preferences-desktop-theme lxappearance
EOF

# Script Startup saat Login
cat << 'EOF' > "$ICEWM_DIR/startup"
#!/bin/sh
xsetroot -solid "#1E222A" &

if command -v picom >/dev/null 2>&1; then
    picom -b --backend xrender --no-fading-openclose &
fi

if command -v dunst >/dev/null 2>&1; then
    dunst &
fi

if command -v networkmgr >/dev/null 2>&1; then
    (sleep 2 && networkmgr) &
fi
EOF
chmod +x "$ICEWM_DIR/startup"

# 9. Konfigurasi jgmenu (Dark Modern & Selaras dengan IceWM)
log_info "Menyiapkan konfigurasi Dark Mode untuk jgmenu..."
JGMENU_DIR="$USER_HOME/.config/jgmenu"
mkdir -p "$JGMENU_DIR"
cat << 'EOF' > "$JGMENU_DIR/jgmenurc"
tint2_look          = 0
menu_margin_x       = 8
menu_margin_y       = 36
menu_width          = 240
menu_padding_top    = 8
menu_padding_right  = 8
menu_padding_bottom = 8
menu_padding_left   = 8
menu_radius         = 8
menu_border         = 1
item_height         = 28
icon_theme          = Papirus-Dark
icon_size           = 20
font                = Noto Sans 10
color_menu_bg       = #2E3440 95
color_menu_border   = #4C566A 100
color_norm_bg       = #000000 0
color_norm_fg       = #ECEFF4 100
color_sel_bg        = #4C566A 100
color_sel_fg        = #88C0D0 100
color_sep_fg        = #4C566A 80
EOF

# 10. Konfigurasi GTK3 Dark Theme (untuk PCManFM & lxappearance)
GTK3_DIR="$USER_HOME/.config/gtk-3.0"
mkdir -p "$GTK3_DIR"
cat << 'EOF' > "$GTK3_DIR/settings.ini"
[Settings]
gtk-theme-name=Arc-Dark
gtk-icon-theme-name=Papirus-Dark
gtk-font-name=Noto Sans 10
gtk-application-prefer-dark-theme=1
EOF

# 11. File .xinitrc (cadangan jika login via startx)
cat << 'EOF' > "$USER_HOME/.xinitrc"
#!/bin/sh
export GTK_THEME=Arc-Dark
exec icewm-session
EOF
chmod +x "$USER_HOME/.xinitrc"

chown -R "$TARGET_USER:$TARGET_USER" "$USER_HOME/.icewm" "$USER_HOME/.config" "$USER_HOME/.xinitrc"

printf "\n${GREEN}==============================================================${NC}\n"
printf "${GREEN}  ShinraOS (IceWM + SDDM + Falkon + jgmenu) Berhasil Diinstal!${NC}\n"
printf "${GREEN}==============================================================${NC}\n"
printf "1. Restart komputer: ${YELLOW}reboot${NC}\n"
printf "2. Di layar SDDM, pilih sesi ${YELLOW}IceWM (ShinraOS)${NC} lalu login.\n"
printf "3. Gunakan tombol ${YELLOW}Menu${NC} di taskbar untuk membuka jgmenu,\n"
printf "   dan tombol ${YELLOW}Tampilan${NC} (lxappearance) untuk mengganti tema/ikon.\n\n"