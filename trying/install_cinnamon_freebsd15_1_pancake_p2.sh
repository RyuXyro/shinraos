#!/bin/sh
# ==============================================================================
# ShinraOS (FreeBSD 15.1 - Codename Pancake) - Cinnamon Installer + Checker + Fixer
# Revisi: p5 (Polkit + ACPI/devd + UPower + dconf + ConsoleKit2 + i915kms fix)
# Hardware: Orico Transparent USB Enclosure + Midasforce SSD 128GB
# Modes: (default) install+check | --check | --fix | --help
# ==============================================================================

set -eu

MODE="install"
TARGET_USER="${SHINRA_USER:-}"
LOG_FILE="/var/log/shinraos-cinnamon-installer.log"
XORG_FALLBACK_CONF="/usr/local/etc/X11/xorg.conf.d/20-shinraos-fallback.conf"
UPOWER_CONF="/usr/local/etc/UPower/UPower.conf"
POLKIT_RULE="/usr/local/etc/polkit-1/rules.d/50-shinraos-no-auto-poweroff.rules"
SYSCTL_CONF="/etc/sysctl.conf"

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
  ./install_cinnamon_freebsd15_1_pancake-p5.sh          Instalasi penuh Cinnamon + proteksi penuh baterai soak (p5)
  ./install_cinnamon_freebsd15_1_pancake-p5.sh --check  Diagnosa saja (UPower, Polkit, ACPI, procfs, DRM/GPU, SDDM & Xorg)
  ./install_cinnamon_freebsd15_1_pancake-p5.sh --fix    Perbaiki UPower/Polkit/ACPI/dconf/autostart, pkg lock, procfs, rc.conf, Xorg, chown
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
            TARGET_USER=$(awk -F: '$3 >= 1001 && $1 != "nobody" { print $1; exit }' /etc/passwd || true)
        fi
    fi
    if [ -z "$TARGET_USER" ] || ! id "$TARGET_USER" >/dev/null 2>&1; then
        log_err "User '$TARGET_USER' tidak ditemukan. Buat dulu dengan 'adduser'."
        exit 1
    fi
    USER_HOME=$(eval echo "~$TARGET_USER")
}

detect_gpu_vendor() {
    VGA_BLOCK=$(pciconf -lv 2>/dev/null | awk '/^(vgapci|drm)[0-9]*@/ {flag=1} flag; flag && /^$/ {flag=0}' || true)
    if printf "%s" "$VGA_BLOCK" | grep -qiE 'nvidia'; then
        echo "nvidia"
    elif printf "%s" "$VGA_BLOCK" | grep -qiE 'intel'; then
        echo "intel"
    elif printf "%s" "$VGA_BLOCK" | grep -qiE 'amd|ati|radeon'; then
        echo "amd"
    else
        if pciconf -lv 2>/dev/null | grep -iE 'class=0x030' | grep -qi 'intel'; then
            echo "intel"
        elif pciconf -lv 2>/dev/null | grep -iE 'class=0x030' | grep -qiE 'amd|ati|radeon'; then
            echo "amd"
        elif pciconf -lv 2>/dev/null | grep -iE 'class=0x030' | grep -qi 'nvidia'; then
            echo "nvidia"
        else
            echo "unknown"
        fi
    fi
}

drm_kmod_installed() {
    pkg info -q 2>/dev/null | grep -qE '^drm(-[0-9]+)?-kmod'
}

write_xorg_fallback() {
    mkdir -p "$(dirname "$XORG_FALLBACK_CONF")"
    cat << 'EOF' > "$XORG_FALLBACK_CONF"
Section "Device"
    Identifier  "ShinraOS Display Fallback"
    Driver      "scfb"
EndSection

Section "Screen"
    Identifier  "ShinraOS Screen"
    Device      "ShinraOS Display Fallback"
EndSection
EOF
    log_ok "Menulis konfigurasi fallback Xorg: $XORG_FALLBACK_CONF"
}

configure_procfs() {
    local do_fix="$1"
    if ! grep -qE '[[:space:]]/proc[[:space:]]+procfs' /etc/fstab 2>/dev/null; then
        log_warn "Entri procfs belum ada di /etc/fstab."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            echo "proc /proc procfs rw 0 0" >> /etc/fstab
            log_ok "Menambahkan procfs ke /etc/fstab."
        fi
    else
        log_ok "procfs sudah terdaftar di /etc/fstab."
    fi

    if ! mount | grep -qE '^procfs on /proc '; then
        log_warn "/proc (procfs) belum ter-mount."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            mount -t procfs proc /proc >>"$LOG_FILE" 2>&1 || true
            log_ok "Mencoba mount /proc (procfs)."
        fi
    else
        log_ok "/proc (procfs) sudah ter-mount."
    fi
}

configure_power_safeguards() {
    local do_fix="$1"
    log_info "Memeriksa proteksi auto-shutdown (p5: UPower + Polkit + ACPI + dconf + Autostart)..."

    # 1. UPower: matikan CriticalPowerAction=PowerOff & set IgnoreLid=true
    if [ -f "$UPOWER_CONF" ] && grep -qE '^CriticalPowerAction=Ignore$' "$UPOWER_CONF" 2>/dev/null; then
        log_ok "UPower CriticalPowerAction sudah diatur ke Ignore."
    else
        log_warn "UPower CriticalPowerAction belum diatur ke Ignore."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            mkdir -p /usr/local/etc/UPower
            cat << 'EOF' > "$UPOWER_CONF"
[UPower]
EnableWattsUpPro=false
NoPollBatteries=false
IgnoreLid=true
UsePercentageForPolicy=false
PercentageLow=0
PercentageCritical=0
PercentageAction=0
TimeLow=0
TimeCritical=0
TimeAction=0
CriticalPowerAction=Ignore
EOF
            log_ok "Menulis ulang $UPOWER_CONF (CriticalPowerAction=Ignore, IgnoreLid=true, threshold=0)."
        fi
    fi

    # 2. Polkit rule: blokir shutdown/suspend/hibernate otomatis dari ConsoleKit2/login1
    if [ -f "$POLKIT_RULE" ]; then
        log_ok "Aturan Polkit anti-auto-poweroff sudah terpasang: $POLKIT_RULE"
    else
        log_warn "Aturan Polkit anti-auto-poweroff belum terpasang."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            mkdir -p "$(dirname "$POLKIT_RULE")"
            cat << 'EOF' > "$POLKIT_RULE"
// ShinraOS p5: Blokir aksi auto power-off/suspend/hibernate dari sesi desktop
polkit.addRule(function(action, subject) {
    if ((action.id == "org.freedesktop.login1.power-off" ||
         action.id == "org.freedesktop.login1.power-off-multiple-sessions" ||
         action.id == "org.freedesktop.login1.suspend" ||
         action.id == "org.freedesktop.login1.hibernate" ||
         action.id == "org.freedesktop.consolekit.system.stop" ||
         action.id == "org.freedesktop.consolekit.system.stop-multiple-users" ||
         action.id == "org.freedesktop.consolekit.system.suspend" ||
         action.id == "org.freedesktop.consolekit.system.hibernate") &&
        subject.local) {
        return polkit.Result.AUTH_ADMIN;
    }
});
EOF
            log_ok "Menulis aturan Polkit: $POLKIT_RULE"
        fi
    fi

    # 3. ACPI sysctl: cegah tombol power/lid palsu memicu shutdown/sleep langsung
    if ! grep -q '^hw.acpi.lid_switch_state=' "$SYSCTL_CONF" 2>/dev/null; then
        log_warn "hw.acpi.lid_switch_state belum disetel ke NONE di $SYSCTL_CONF."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            echo "hw.acpi.lid_switch_state=NONE" >> "$SYSCTL_CONF"
            sysctl hw.acpi.lid_switch_state=NONE >>"$LOG_FILE" 2>&1 || true
            log_ok "Menyetel hw.acpi.lid_switch_state=NONE."
        fi
    fi

    # 4. Override dconf sistem (/usr/local/etc/dconf) + user gsettings
    if [ "$do_fix" = "1" ]; then
        mkdir -p /usr/local/etc/dconf/profile /usr/local/etc/dconf/db/local.d
        cat << 'EOF' > /usr/local/etc/dconf/profile/user
user-db:user
system-db:local
EOF
        cat << 'EOF' > /usr/local/etc/dconf/db/local.d/00-shinraos-power
[org/cinnamon/settings-daemon/plugins/power]
critical-battery-action='nothing'
sleep-inactive-ac-timeout=0
sleep-inactive-battery-timeout=0
sleep-inactive-ac-type='nothing'
sleep-inactive-battery-type='nothing'
lid-close-ac-action='nothing'
lid-close-battery-action='nothing'
EOF
        command -v dconf >/dev/null 2>&1 && dconf update >>"$LOG_FILE" 2>&1 || true
        log_ok "Menulis lock/default sistem dconf untuk power Cinnamon."
    fi

    if command -v gsettings >/dev/null 2>&1 && [ "$do_fix" = "1" ]; then
        su -m "$TARGET_USER" -c "dbus-launch gsettings set org.cinnamon.settings-daemon.plugins.power critical-battery-action 'nothing'" >>"$LOG_FILE" 2>&1 || true
        su -m "$TARGET_USER" -c "dbus-launch gsettings set org.cinnamon.settings-daemon.plugins.power sleep-inactive-ac-timeout 0" >>"$LOG_FILE" 2>&1 || true
        su -m "$TARGET_USER" -c "dbus-launch gsettings set org.cinnamon.settings-daemon.plugins.power sleep-inactive-battery-timeout 0" >>"$LOG_FILE" 2>&1 || true
        su -m "$TARGET_USER" -c "dbus-launch gsettings set org.cinnamon.settings-daemon.plugins.power sleep-inactive-ac-type 'nothing'" >>"$LOG_FILE" 2>&1 || true
        su -m "$TARGET_USER" -c "dbus-launch gsettings set org.cinnamon.settings-daemon.plugins.power sleep-inactive-battery-type 'nothing'" >>"$LOG_FILE" 2>&1 || true
        su -m "$TARGET_USER" -c "dbus-launch gsettings set org.cinnamon.settings-daemon.plugins.power lid-close-ac-action 'nothing'" >>"$LOG_FILE" 2>&1 || true
        su -m "$TARGET_USER" -c "dbus-launch gsettings set org.cinnamon.settings-daemon.plugins.power lid-close-battery-action 'nothing'" >>"$LOG_FILE" 2>&1 || true
        log_ok "Menyetel gsettings daya Cinnamon user $TARGET_USER ke 'nothing'."
    fi

    # 5. Nonaktifkan autostart power manager di XFCE & Cinnamon
    AUTOSTART_DIR="$USER_HOME/.config/autostart"
    mkdir -p "$AUTOSTART_DIR"
    if [ "$do_fix" = "1" ]; then
        for f in xfce4-power-manager.desktop cinnamon-settings-daemon-power.desktop; do
            cat << 'EOF' > "$AUTOSTART_DIR/$f"
[Desktop Entry]
Hidden=true
EOF
            chown "$TARGET_USER:$TARGET_USER" "$AUTOSTART_DIR/$f"
        done
        log_ok "Menonaktifkan autostart xfce4-power-manager dan cinnamon-settings-daemon-power."
    fi

    # 6. Restart upowerd & polkitd jika sedang berjalan agar langsung membaca config baru
    if [ "$do_fix" = "1" ]; then
        pgrep -x upowerd >/dev/null 2>&1 && { pkill -x upowerd || true; log_ok "Mereload upowerd."; }
        pgrep -x polkitd >/dev/null 2>&1 && { pkill -x polkitd || true; log_ok "Mereload polkitd."; }
    fi
}

configure_drm_and_kld() {
    local do_fix="$1"
    local gpu
    gpu=$(detect_gpu_vendor)
    log_info "Deteksi GPU: $gpu"

    current_kld=$(sysrc -n kld_list 2>/dev/null || true)

    if printf "%s" "$current_kld" | grep -qw 'drm-kmod'; then
        log_warn "Ditemukan metaport 'drm-kmod' di kld_list (bukan file .ko)."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            sysrc kld_list-="drm-kmod" >>"$LOG_FILE" 2>&1 || true
            log_ok "Menghapus 'drm-kmod' dari kld_list."
        fi
    fi

    kmod_target=""
    wrong_kmods=""
    case "$gpu" in
        intel)
            kmod_target="i915kms"
            wrong_kmods="amdgpu radeonkms"
            ;;
        amd)
            kmod_target="amdgpu"
            wrong_kmods="i915kms"
            ;;
        nvidia)
            kmod_target=""
            wrong_kmods="i915kms amdgpu"
            ;;
        *)
            kmod_target=""
            wrong_kmods=""
            ;;
    esac

    for wk in $wrong_kmods; do
        if printf "%s" "$(sysrc -n kld_list 2>/dev/null || true)" | grep -qw "$wk"; then
            log_warn "Ditemukan modul GPU yang tidak cocok ($wk) di kld_list untuk GPU $gpu."
            mark_issue
            if [ "$do_fix" = "1" ]; then
                sysrc kld_list-="$wk" >>"$LOG_FILE" 2>&1 || true
                log_ok "Menghapus '$wk' dari kld_list di /etc/rc.conf."
            fi
        fi
    done

    if drm_kmod_installed; then
        log_ok "Paket DRM kmod terpasang."
        if [ -n "$kmod_target" ]; then
            if ! printf "%s" "$(sysrc -n kld_list 2>/dev/null || true)" | grep -qw "$kmod_target"; then
                log_warn "Modul $kmod_target belum ada di kld_list."
                mark_issue
                if [ "$do_fix" = "1" ]; then
                    sysrc kld_list+="$kmod_target" >>"$LOG_FILE" 2>&1 || true
                    log_ok "Menambahkan $kmod_target ke kld_list di /etc/rc.conf."
                fi
            fi
            if [ "$do_fix" = "1" ] && ! kldstat -q -m "$kmod_target" 2>/dev/null; then
                kldload "$kmod_target" >>"$LOG_FILE" 2>&1 || true
                log_ok "Mencoba memuat modul $kmod_target sekarang."
            fi
        fi

        if [ -e /dev/dri/card0 ]; then
            if [ -f "$XORG_FALLBACK_CONF" ]; then
                log_warn "DRM /dev/dri/card0 aktif, tetapi fallback scfb masih ada."
                mark_issue
                if [ "$do_fix" = "1" ]; then
                    rm -f "$XORG_FALLBACK_CONF"
                    log_ok "Menghapus $XORG_FALLBACK_CONF."
                fi
            fi
        else
            if [ ! -f "$XORG_FALLBACK_CONF" ]; then
                log_warn "/dev/dri/card0 belum tersedia; fallback Xorg belum dibuat."
                mark_issue
                if [ "$do_fix" = "1" ]; then
                    write_xorg_fallback
                fi
            fi
        fi
    else
        log_warn "Tidak ada paket drm-kmod terpasang di sistem."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            write_xorg_fallback
        fi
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
        return 0
    else
        log_warn "Gagal/tidak ada di repo: $pkg_name (lihat $LOG_FILE)"
        return 1
    fi
}

install_drm_stack() {
    local gpu
    gpu=$(detect_gpu_vendor)
    local drm_installed=0

    for candidate in drm-kmod drm-61-kmod drm-66-kmod drm-515-kmod; do
        if pkg rquery '%n' "$candidate" >/dev/null 2>&1; then
            if install_pkg_safe "$candidate"; then
                drm_installed=1
                break
            fi
        fi
    done

    if [ "$drm_installed" -eq 1 ]; then
        install_pkg_safe "gpu-firmware-kmod" || true
        case "$gpu" in
            intel)
                sysrc kld_list-="amdgpu" >>"$LOG_FILE" 2>&1 || true
                sysrc kld_list+="i915kms" >>"$LOG_FILE" 2>&1 || true
                kldload i915kms >>"$LOG_FILE" 2>&1 || true
                ;;
            amd)
                sysrc kld_list-="i915kms" >>"$LOG_FILE" 2>&1 || true
                sysrc kld_list+="amdgpu" >>"$LOG_FILE" 2>&1 || true
                kldload amdgpu >>"$LOG_FILE" 2>&1 || true
                ;;
            nvidia)
                install_pkg_safe "nvidia-drm-kmod" || true
                sysrc kld_list+="nvidia-modeset" >>"$LOG_FILE" 2>&1 || true
                ;;
        esac
        rm -f "$XORG_FALLBACK_CONF"
    else
        log_warn "Varian drm-kmod tidak tersedia di repo aktif; mengaktifkan driver fallback scfb/vesa."
        install_pkg_safe "xf86-video-scfb" || true
        install_pkg_safe "xf86-video-vesa" || true
        write_xorg_fallback
    fi
}

# ------------------------------------------------------------------------------
# CHECKER & TROUBLESHOOTER
# ------------------------------------------------------------------------------
run_checker() {
    local do_fix="$1"
    ISSUES=0

    log_info "=== ShinraOS Cinnamon Checker p5 (mode fix=${do_fix}) ==="

    REL=$(freebsd-version 2>/dev/null || uname -r)
    log_info "Versi sistem: $REL"
    AVAIL_KB=$(df -k / | awk 'NR==2 {print $4}')
    if [ "${AVAIL_KB:-0}" -lt 5242880 ]; then
        log_warn "Sisa ruang '/' kurang dari 5 GB (${AVAIL_KB:-0} KB)."
        mark_issue
    else
        log_ok "Sisa ruang '/' mencukupi."
    fi

    if [ -f /var/db/pkg/lock ] || pgrep -x pkg >/dev/null 2>&1; then
        log_warn "Terdeteksi lock/proses pkg aktif."
        mark_issue
        if [ "$do_fix" = "1" ] && ! pgrep -x pkg >/dev/null 2>&1; then
            rm -f /var/db/pkg/lock
            log_ok "Menghapus /var/db/pkg/lock yang yatim."
        fi
    fi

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

    configure_procfs "$do_fix"
    configure_drm_and_kld "$do_fix"
    configure_power_safeguards "$do_fix"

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

    XSESS_CIN="/usr/local/share/xsessions/cinnamon.desktop"
    XSESS_CIN2D="/usr/local/share/xsessions/cinnamon2d.desktop"
    if [ ! -f "$XSESS_CIN" ] && [ ! -f "$XSESS_CIN2D" ]; then
        log_warn "File sesi SDDM Cinnamon tidak ditemukan di /usr/local/share/xsessions/."
        mark_issue
        if [ "$do_fix" = "1" ]; then
            mkdir -p /usr/local/share/xsessions
            cat << 'EOF' > "$XSESS_CIN"
[Desktop Entry]
Name=Cinnamon (ShinraOS)
Comment=This session logs you into Cinnamon
Exec=cinnamon-session
TryExec=cinnamon-session
Icon=cinnamon
Type=Application
EOF
            log_ok "Membuat ulang $XSESS_CIN."
        fi
    else
        log_ok "File sesi SDDM Cinnamon tersedia."
    fi

    for bin in Xorg cinnamon cinnamon-session sddm falkon pcmanfm xfce4-terminal mousepad audacious celluloid viewnior; do
        if ! command -v "$bin" >/dev/null 2>&1; then
            log_warn "Binary tidak ditemukan di PATH: $bin"
            mark_issue
        fi
    done

    if ! pkg info -q gtk-arc-themes 2>/dev/null && ! pkg info -q gtk-arc-theme 2>/dev/null; then
        log_warn "Paket tema Arc (gtk-arc-themes / gtk-arc-theme) belum terpasang."
        mark_issue
    fi

    for d in "$USER_HOME/.config" "$USER_HOME/.config/gtk-3.0" "$USER_HOME/.local"; do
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

    if [ -r /dev/sndstat ]; then
        log_info "Audio default: $(grep -E 'default:' /dev/sndstat 2>/dev/null || echo 'cek cat /dev/sndstat')"
    fi

    if [ "$ISSUES" -eq 0 ]; then
        log_ok "Tidak ada masalah terdeteksi."
    else
        log_warn "Total temuan: $ISSUES (jalankan dengan --fix untuk perbaikan otomatis)."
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
log_info "Memulai instalasi ShinraOS Pancake (Cinnamon) p5 untuk user: $TARGET_USER ($USER_HOME)"

if ! grep -q 'vfs.usermount=1' "$SYSCTL_CONF" 2>/dev/null; then
    echo "vfs.usermount=1" >> "$SYSCTL_CONF"
fi

configure_procfs "1"

env ASSUME_ALWAYS_YES=YES pkg bootstrap -f >>"$LOG_FILE" 2>&1 || true
pkg update -f >>"$LOG_FILE" 2>&1 || { log_err "pkg update gagal. Cek jaringan/DNS."; exit 1; }

CORE_PKGS="
xorg-minimal xauth xrandr xsetroot cinnamon sddm
dbus consolekit2 falkon pcmanfm xfce4-terminal
mousepad audacious celluloid viewnior
networkmgr mixertui papirus-icon-theme
noto-basic noto-emoji gvfs fusefs-exfat fusefs-ntfs sudo
"
for p in $CORE_PKGS; do
    install_pkg_safe "$p" || true
done

install_drm_stack

if pkg rquery '%n' gtk-arc-themes >/dev/null 2>&1; then
    install_pkg_safe "gtk-arc-themes" || true
elif pkg rquery '%n' gtk-arc-theme >/dev/null 2>&1; then
    install_pkg_safe "gtk-arc-theme" || true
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

mkdir -p "$USER_HOME/.config/gtk-3.0"

cat << 'EOF' > "$USER_HOME/.config/gtk-3.0/settings.ini"
[Settings]
gtk-theme-name=Arc-Dark
gtk-icon-theme-name=Papirus-Dark
gtk-font-name=Noto Sans 10
gtk-application-prefer-dark-theme=1
EOF

cat << 'EOF' > "$USER_HOME/.xinitrc"
#!/bin/sh
export XDG_CURRENT_DESKTOP=X-Cinnamon
export DESKTOP_SESSION=cinnamon
export GTK_THEME=Arc-Dark
if command -v dbus-launch >/dev/null 2>&1; then
    exec dbus-launch --exit-with-session cinnamon-session
else
    exec cinnamon-session
fi
EOF
chmod +x "$USER_HOME/.xinitrc"

chown -R "$TARGET_USER:$TARGET_USER" "$USER_HOME/.config" "$USER_HOME/.xinitrc"

run_checker "1"
log_info "Selesai (p5). Log tersimpan di $LOG_FILE. Silakan reboot lalu pilih sesi Cinnamon di SDDM."
