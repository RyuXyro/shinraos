#!/bin/sh
# ==============================================================================
# ShinraOS (FreeBSD 15.1) - Installer + Checker + Troubleshooter
# Hardware: Orico Transparent USB Enclosure + Midasforce SSD 128GB
# Modes: (default) install+check | --check | --fix | --help
# ==============================================================================

set -eu

MODE="install"
TARGET_USER="${SHINRA_USER:-}"
LOG_FILE="/var/log/shinraos-installer.log"

GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log_info() { printf "${BLUE}[INFO]${NC} %s\n" "$1" | tee -a "$LOG_FILE"; }
log_ok()   { printf "${GREEN}[OK]${NC} %s\n" "$1" | tee -a "$LOG_FILE"; }
log_warn() { printf "${YELLOW}[WARN]${NC} %s\n" "$1" | tee -a "$LOG_FILE"; }
log_err()  { printf "${RED}[ERROR]${NC} %s\n" "$1" | tee -a "$LOG_FILE"; }

ISSUES=0
mark_issue() { ISSUES=$((ISSUES + 1)); }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --check) MODE="check" ;;
        --fix)   MODE="fix" ;;
        --help|-h)
            cat << 'EOF'
Penggunaan:
  ./install_shinraos.sh          Instalasi penuh + checker/repair
  ./install_shinraos.sh --check  Diagnosa saja (tanpa mengubah sistem)
  ./install_shinraos.sh --fix    Perbaiki masalah umum (pkg lock, rc.conf, Xsession, chown)
EOF
            exit 0
            ;;
        *) log_err "Argumen tidak dikenal: $1"; exit 1 ;;
    esac
    shift
done

if [ "$(id -u)" -ne 0 ]; then
    log_err "Jalankan sebagai root (su -)."
    exit 1
fi

mkdir -p "$(dirname "$LOG_FILE")"
touch "$LOG_FILE"

resolve_user() {
    if [ -z "$TARGET_USER" ]; then
        if [ "$MODE" = "install" ]; then
            printf "Masukkan username pengguna ShinraOS: "
            read -r TARGET_USER
        else
            # Cari user non-system pertama (UID >= 1001) sebagai default diagnostik
            TARGET_USER=$(awk -F: '$3 >= 1001 && $1 != "nobody" { print $1; exit }' /etc/passwd || true)
        fi
    fi
    if [ -z "$TARGET_USER" ] || ! id "$TARGET_USER" >/dev/null 2>&1; then
        log_err "User '$TARGET_USER' tidak ditemukan. Buat dulu dengan 'adduser'."
        exit 1
    fi
    USER_HOME=$(eval echo "~$TARGET_USER")
}

# ------------------------------------------------------------------------------
# CHECKER & TROUBLESHOOTER
# ------------------------------------------------------------------------------
run_checker() {
    local do_fix="$1"
    ISSUES=0

    log_info "=== ShinraOS Checker (mode fix=${do_fix}) ==="

    # 1. FreeBSD release & disk space (SSD 128GB)
    REL=$(freebsd-version 2>/dev/null || uname -r)
    log_info "Versi sistem: $REL"
    AVAIL_KB=$(df -k / | awk 'NR==2 {print $4}')
    if [ "${AVAIL_KB:-0}" -lt 5242880 ]; then
        log_warn "Sisa ruang '/' kurang dari 5 GB (${AVAIL_KB:-0} KB)."
        mark_issue
    else
        log_ok "Sisa ruang '/' mencukupi."
    fi

    # 2. Lock file / repo pkg
    if [ -f /var/db/pkg/lock ] || pgrep -x pkg >/dev/null 2>&1; then
        log_warn "Terdeteksi lock/proses pkg aktif."
        mark_issue
        if [ "$do_fix" = "1" ] && ! pgrep -x pkg >/dev/null 2>&1; then
            rm -f /var/db/pkg/lock
            log_ok "Menghapus /var/db/pkg/lock yang yatim."
        fi
    fi

    # 3. Boot delay & mount USB
    if ! grep -q 'kern.cam.boot_delay' /boot/loader.conf 2>/dev/null; then
        log_warn "kern.cam.boot_delay belum ada di /boot/loader.conf."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            echo 'kern.cam.boot_delay="10000"' >> /boot/loader.conf
            log_ok "Menambahkan kern.cam.boot_delay=\"10000\"."
        fi
    else
        log_ok "kern.cam.boot_delay terkonfigurasi."
    fi

    # 4. Layanan rc.conf & grup user
    for svc in dbus_enable sddm_enable moused_enable; do
        val=$(sysrc -n "$svc" 2>/dev/null || echo "NO")
        if [ "$val" != "YES" ]; then
            log_warn "$svc belum YES (saat ini: $val)."
            mark_issue
            if [ "$do_fix" = "1" ]; then
                sysrc "${svc}=YES"
                log_ok "Mengaktifkan $svc."
            fi
        fi
    done

    for grp in video wheel; do
        if ! id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qx "$grp"; then
            log_warn "User $TARGET_USER belum di grup $grp."
            mark_issue
            if [ "$do_fix" = "1" ]; then
                pw groupmod "$grp" -m "$TARGET_USER"
                log_ok "Menambahkan $TARGET_USER ke grup $grp."
            fi
        fi
    done

    # 5. SDDM Xsession entry
    XSESS="/usr/local/share/xsessions/icewm-session.desktop"
    if [ ! -f "$XSESS" ]; then
        log_warn "File sesi SDDM hilang: $XSESS"
        mark_issue
        if [ "$do_fix" = "1" ]; then
            mkdir -p /usr/local/share/xsessions
            cat << 'EOF' > "$XSESS"
[Desktop Entry]
Encoding=UTF-8
Name=IceWM (ShinraOS)
Comment=Lightweight Modern Dark Desktop
Exec=icewm-session
Icon=icewm
Type=Application
EOF
            log_ok "Membuat ulang $XSESS."
        fi
    fi

    # 6. Binary & paket penting (dengan fallback gtk-arc-themes)
    for bin in Xorg icewm sddm falkon pcmanfm xfce4-terminal mousepad audacious celluloid viewnior lxappearance jgmenu_run; do
        if ! command -v "$bin" >/dev/null 2>&1; then
            log_warn "Binary tidak ditemukan di PATH: $bin"
            mark_issue
        fi
    done

    if ! pkg info -q gtk-arc-themes gtk-arc-theme 2>/dev/null; then
        log_warn "Paket tema Arc (gtk-arc-themes / gtk-arc-theme) belum terpasang."
        mark_issue
    fi

    # 7. Kepemilikan folder user
    for d in "$USER_HOME/.icewm" "$USER_HOME/.config" "$USER_HOME/.config/jgmenu" "$USER_HOME/.config/gtk-3.0"; do
        if [ -d "$d" ]; then
            owner=$(stat -f "%Su" "$d" 2>/dev/null || true)
            if [ "$owner" != "$TARGET_USER" ]; then
                log_warn "Owner $d adalah '$owner', seharusnya '$TARGET_USER'."
                mark_issue
                if [ "$do_fix" = "1" ]; then
                    chown -R "$TARGET_USER:$TARGET_USER" "$d"
                    log_ok "Memperbaiki chown pada $d."
                fi
            fi
        fi
    done

    # 8. Ringkasan audio (informasi)
    if [ -r /dev/sndstat ]; then
        log_info "Audio default: $(grep -E 'default:' /dev/sndstat 2>/dev/null || echo 'cek cat /dev/sndstat')"
    fi

    if [ "$ISSUES" -eq 0 ]; then
        log_ok "Tidak ada masalah terdeteksi."
    else
        log_warn "Total temuan: $ISSUES (jalankan dengan --fix untuk perbaikan otomatis)."
    fi
}

install_pkg_safe() {
    local pkg_name="$1"
    if pkg info -q "$pkg_name" 2>/dev/null; then
        log_ok "Sudah terpasang: $pkg_name"
        return 0
    fi
    if pkg install -y "$pkg_name" >>"$LOG_FILE" 2>&1; then
        log_ok "Terinstal: $pkg_name"
    else
        log_warn "Gagal/tidak ada di repo: $pkg_name (lihat $LOG_FILE)"
    fi
}

resolve_user

if [ "$MODE" = "check" ]; then
    run_checker "0"
    exit 0
fi

if [ "$MODE" = "fix" ]; then
    run_checker "1"
    exit 0
fi

# ------------------------------------------------------------------------------
# INSTALLER UTAMA
# ------------------------------------------------------------------------------
log_info "Memulai instalasi ShinraOS untuk user: $TARGET_USER ($USER_HOME)"

if ! grep -q 'vfs.usermount=1' /etc/sysctl.conf 2>/dev/null; then
    echo "vfs.usermount=1" >> /etc/sysctl.conf
fi

env ASSUME_ALWAYS_YES=YES pkg bootstrap -f >>"$LOG_FILE" 2>&1 || true
pkg update -f >>"$LOG_FILE" 2>&1 || { log_err "pkg update gagal. Cek jaringan/DNS."; exit 1; }

CORE_PKGS="
xorg-minimal xauth xrandr xsetroot icewm sddm falkon pcmanfm xfce4-terminal
mousepad audacious celluloid viewnior lxappearance jgmenu
networkmgr mixertui dunst libnotify picom papirus-icon-theme
noto-basic noto-emoji gvfs fusefs-exfat fusefs-ntfs sudo
"
for p in $CORE_PKGS; do
    install_pkg_safe "$p"
done

# Cek nama paket Arc di repo aktif (gtk-arc-themes vs gtk-arc-theme)
if pkg rquery '%n' gtk-arc-themes >/dev/null 2>&1; then
    install_pkg_safe "gtk-arc-themes"
elif pkg rquery '%n' gtk-arc-theme >/dev/null 2>&1; then
    install_pkg_safe "gtk-arc-theme"
else
    log_warn "Paket tema Arc tidak ditemukan di repo aktif; lanjutkan dengan tema bawaan."
fi

sysrc kld_list+="fusefs" >>"$LOG_FILE" 2>&1 || true

mkdir -p /usr/local/etc/sddm.conf.d
cat << 'EOF' > /usr/local/etc/sddm.conf.d/10-shinraos.conf
[Theme]
Current=maldives

[General]
Numlock=on
EOF

ICEWM_DIR="$USER_HOME/.icewm"
mkdir -p "$ICEWM_DIR" "$USER_HOME/.config/jgmenu" "$USER_HOME/.config/gtk-3.0"

cat << 'EOF' > "$ICEWM_DIR/preferences"
TaskBarAtTop=0
TaskBarShowClock=1
TaskBarClockLeds=0
TaskBarShowShowDesktopButton=1
TaskBarShowWorkspaces=0
TimeFormat="%H:%M"
DateFormat="%d %b %Y"
TitleFontNameXft="Noto Sans:size=10:bold"
MenuFontNameXft="Noto Sans:size=10"
ColorNormalBorder="rgb:2E/34/40"
ColorActiveBorder="rgb:88/C0/D0"
ColorNormalTitleBar="rgb:2E/34/40"
ColorActiveTitleBar="rgb:3B/42/52"
ColorDefaultTaskBar="rgb:2E/34/40"
DesktopBackgroundColor="rgb:1E/22/2A"
EOF

cat << 'EOF' > "$ICEWM_DIR/menu"
prog "Menu Aplikasi (jgmenu)" start-here jgmenu_run
separator
prog "Falkon" falkon falkon
prog "PCManFM" folder pcmanfm
prog "Mousepad" accessories-text-editor mousepad
prog "Terminal" utilities-terminal xfce4-terminal
separator
menu "Multimedia" applications-multimedia {
    prog "Audacious" audacious audacious
    prog "Celluloid" celluloid celluloid
    prog "Viewnior" viewnior viewnior
}
menu "Pengaturan" preferences-desktop {
    prog "Tema & Ikon (lxappearance)" preferences-desktop-theme lxappearance
    prog "WiFi (networkmgr)" network-wireless networkmgr
    prog "Volume (mixertui)" audio-volume-high xfce4-terminal -e mixertui
}
EOF

cat << 'EOF' > "$ICEWM_DIR/toolbar"
prog "Menu" start-here jgmenu_run
prog "Falkon" falkon falkon
prog "Files" folder pcmanfm
prog "Editor" accessories-text-editor mousepad
prog "Terminal" utilities-terminal xfce4-terminal
prog "Tema" preferences-desktop-theme lxappearance
EOF

cat << 'EOF' > "$ICEWM_DIR/startup"
#!/bin/sh
xsetroot -solid "#1E222A" &
command -v picom >/dev/null 2>&1 && picom -b --backend xrender --no-fading-openclose &
command -v dunst >/dev/null 2>&1 && dunst &
command -v networkmgr >/dev/null 2>&1 && (sleep 2 && networkmgr) &
EOF
chmod +x "$ICEWM_DIR/startup"

cat << 'EOF' > "$USER_HOME/.config/jgmenu/jgmenurc"
menu_margin_x = 8
menu_margin_y = 36
menu_width = 240
icon_theme = Papirus-Dark
font = Noto Sans 10
color_menu_bg = #2E3440 95
color_sel_bg = #4C566A 100
color_sel_fg = #88C0D0 100
EOF

cat << 'EOF' > "$USER_HOME/.config/gtk-3.0/settings.ini"
[Settings]
gtk-theme-name=Arc-Dark
gtk-icon-theme-name=Papirus-Dark
gtk-font-name=Noto Sans 10
gtk-application-prefer-dark-theme=1
EOF

cat << 'EOF' > "$USER_HOME/.xinitrc"
#!/bin/sh
export GTK_THEME=Arc-Dark
exec icewm-session
EOF
chmod +x "$USER_HOME/.xinitrc"

chown -R "$TARGET_USER:$TARGET_USER" "$USER_HOME/.icewm" "$USER_HOME/.config" "$USER_HOME/.xinitrc"

# Jalankan checker & repair otomatis di akhir instalasi
run_checker "1"
log_info "Selesai. Log tersimpan di $LOG_FILE. Silakan reboot lalu pilih sesi IceWM di SDDM."