#!/bin/sh
set -u

cat << 'EOF'
==========================================================
PEMBERITAHUAN PERUBAHAN SKRIP (FREEBSD 15.1 - INTEL)
----------------------------------------------------------
Skrip ini BERBEDA dengan versi sebelumnya karena menambahkan
paket tambahan XFCE (seperti xfce4-taskmanager,
xfce4-pulseaudio-plugin, xfce4-screenshooter,
xfce4-clipman-plugin, dan komponen pendukung desktop).

Catatan kasus sebelumnya:
Laptop yang harus terus di-charge saat memakai SSD
eksternal (FreeBSD) lalu tiba-tiba shutdown sendiri
kemungkinan besar berkaitan dengan pengaturan manajemen
daya / power management (atau suplai daya port/enclosure).
SSD + enclosure tersebut umumnya aman karena sering
dipakai di NixOS dan rutin diperbarui.
==========================================================
EOF

# ==========================================================
# 1. KONFIGURASI PENGGUNA & VALIDASI AWAL
# ==========================================================
USERNAME="ganti_dengan_username_anda"
FALLBACK_MODE="auto"   # Pilihan: auto | scfb | vesa | modesetting
ENABLE_UNBOUND="yes"   # Pilihan: yes | no

if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] Jalankan skrip ini sebagai root!"
    exit 1
fi

if [ "$USERNAME" = "ganti_dengan_username_anda" ] || ! pw usershow "$USERNAME" >/dev/null 2>&1; then
    echo "[ERROR] Username '$USERNAME' belum diubah atau belum ada di sistem."
    echo "Buat user terlebih dahulu dengan: adduser"
    exit 1
fi

USER_HOME=$(pw usershow "$USERNAME" | cut -d: -f6)

# ==========================================================
# 2. FALLBACK DNS / LOCAL_UNBOUND (JIKA RESOLUSI DNS GAGAL)
# ==========================================================
dns_ok() {
    host pkg.freebsd.org >/dev/null 2>&1 || \
    drill pkg.freebsd.org >/dev/null 2>&1 || \
    getent hosts pkg.freebsd.org >/dev/null 2>&1
}

fix_dns_fallback() {
    echo "[FALLBACK] Menguji resolusi DNS..."
    if dns_ok; then
        echo "[OK] DNS berfungsi normal."
        return 0
    fi

    echo "[WARN] DNS gagal. Mengaktifkan fallback local_unbound / nameserver darurat..."
    if [ "$ENABLE_UNBOUND" = "yes" ]; then
        sysrc local_unbound_enable="YES"
        if [ ! -f /var/unbound/unbound.conf ]; then
            local-unbound-setup -n >/dev/null 2>&1 || true
        fi
        service local_unbound onerestart >/dev/null 2>&1 || service local_unbound start >/dev/null 2>&1 || true
    fi

    if ! dns_ok; then
        if [ ! -f /etc/resolv.conf.bak ] && [ -f /etc/resolv.conf ]; then
            cp /etc/resolv.conf /etc/resolv.conf.bak
        fi
        cat << 'EOF' > /etc/resolv.conf
nameserver 9.9.9.9
nameserver 1.1.1.1
nameserver 8.8.8.8
EOF
    fi
}

fix_dns_fallback

# ==========================================================
# 3. UPDATE PKG DENGAN FALLBACK REPO & MIRROR
# ==========================================================
pkg_update_safe() {
    if pkg update; then
        return 0
    fi
    echo "[WARN] 'pkg update' standar gagal. Mencoba bootstrap & update ulang..."
    pkg bootstrap -y || true
    if pkg update; then
        return 0
    fi
    echo "[FALLBACK] Mencoba paksa refresh katalog pkg (-f)..."
    pkg update -f || return 1
}

pkg_install_safe() {
    for pkg_name in "$@"; do
        if ! pkg install -y "$pkg_name"; then
            echo "[WARN] Gagal menginstal '$pkg_name'. Melanjutkan paket lainnya..."
        fi
    done
}

if ! pkg_update_safe; then
    echo "[ERROR] Tidak dapat memperbarui katalog pkg. Periksa koneksi jaringan/mirror."
    exit 1
fi

# ==========================================================
# 4. INSTALASI XORG DASAR, XFCE, LIGHTDM & AUDIO/FONT
# ==========================================================
pkg_install_safe xorg-minimal xinit xauth xrandr xrdb setxkbmap \
    xf86-input-libinput xf86-video-vesa xf86-video-scfb

pkg_install_safe xfce xfce4-goodies xfce4-taskmanager \
    xfce4-pulseaudio-plugin xfce4-screenshooter xfce4-clipman-plugin \
    lightdm lightdm-gtk-greeter \
    dbus polkit consolekit2 gvfs thunar-volman \
    pulseaudio pavucontrol \
    noto-basic liberation-fonts-ttf dejavu

# ==========================================================
# 5. INSTALASI DRIVER INTEL (DRM-KMOD & MESA)
# ==========================================================
pkg_install_safe drm-kmod mesa-dri

CURRENT_KLD_LIST=$(sysrc -n kld_list 2>/dev/null || true)
case " $CURRENT_KLD_LIST " in
    *" i915kms "*)
        echo "[OK] i915kms sudah ada di kld_list."
        ;;
    *)
        sysrc kld_list+="i915kms"
        ;;
esac

if ! kldstat -q -m i915kms 2>/dev/null; then
    kldload i915kms 2>/dev/null || echo "[WARN] i915kms belum termuat sekarang; akan dicoba saat reboot."
fi

# ==========================================================
# 6. GRUP PENGGUNA, LAYANAN & FILESYSTEM
# ==========================================================
pw groupmod video -m "$USERNAME" 2>/dev/null || true
pw groupmod wheel -m "$USERNAME" 2>/dev/null || true
pw groupmod operator -m "$USERNAME" 2>/dev/null || true

sysrc dbus_enable="YES"
sysrc hald_enable="NO"
sysrc lightdm_enable="YES"

mkdir -p /usr/local/etc/lightdm
if [ -f /usr/local/etc/lightdm/lightdm.conf ]; then
    sed -i '' 's/^[#[:space:]]*greeter-session=.*/greeter-session=lightdm-gtk-greeter/' /usr/local/etc/lightdm/lightdm.conf
fi

if ! grep -qE '^proc[[:space:]]+/proc[[:space:]]+procfs' /etc/fstab; then
    echo "proc           /proc       procfs  rw  0   0" >> /etc/fstab
fi
mount -t procfs proc /proc 2>/dev/null || true

if ! grep -qE '^fdesc[[:space:]]+/dev/fd[[:space:]]+fdescfs' /etc/fstab; then
    echo "fdesc          /dev/fd     fdescfs rw  0   0" >> /etc/fstab
fi
mount -t fdescfs fdesc /dev/fd 2>/dev/null || true

# ==========================================================
# 7. KONFIGURASI XORG FALLBACK (SCFB & VESA)
# ==========================================================
mkdir -p /usr/local/etc/X11/xorg.conf.d
rm -f /usr/local/etc/X11/xorg.conf.d/10-gpu-fallback.conf \
      /usr/local/etc/X11/xorg.conf.d/20-intel-fallback.conf

cat << 'EOF' > /usr/local/etc/X11/xorg.conf.d/99-fallback-scfb.conf.example
Section "Device"
    Identifier "IntelFallback"
    Driver     "scfb"
EndSection
EOF

cat << 'EOF' > /usr/local/etc/X11/xorg.conf.d/99-fallback-vesa.conf.example
Section "Device"
    Identifier "IntelFallback"
    Driver     "vesa"
EndSection
EOF

case "$FALLBACK_MODE" in
    scfb)
        cp /usr/local/etc/X11/xorg.conf.d/99-fallback-scfb.conf.example /usr/local/etc/X11/xorg.conf.d/20-intel-fallback.conf
        ;;
    vesa)
        cp /usr/local/etc/X11/xorg.conf.d/99-fallback-vesa.conf.example /usr/local/etc/X11/xorg.conf.d/20-intel-fallback.conf
        ;;
    modesetting)
        cat << 'EOF' > /usr/local/etc/X11/xorg.conf.d/20-intel-fallback.conf
Section "Device"
    Identifier "IntelFallback"
    Driver     "modesetting"
EndSection
EOF
        ;;
    auto|*)
        ;;
esac

# ==========================================================
# 8. POLKIT & PENGATURAN AWAL POWER MANAGER XFCE
# ==========================================================
mkdir -p /usr/local/etc/polkit-1/rules.d
cat << 'EOF' > /usr/local/etc/polkit-1/rules.d/50-power-xfce.rules
polkit.addRule(function(action, subject) {
    if ((subject.isInGroup("wheel") || subject.isInGroup("operator")) &&
        (action.id.indexOf("org.freedesktop.login1.") === 0 ||
         action.id.indexOf("org.freedesktop.consolekit.system.") === 0)) {
        return polkit.Result.YES;
    }
});
EOF

# Nonaktifkan sleep/hibernate otomatis di awal agar sesi tidak mati mendadak saat uji coba
if [ -n "$USER_HOME" ] && [ -d "$USER_HOME" ]; then
    mkdir -p "$USER_HOME/.config/xfce4/xfconf/xfce-perchannel-xml"
    cat << 'EOF' > "$USER_HOME/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-power-manager.xml"
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-power-manager" version="1.0">
  <property name="xfce4-power-manager" type="empty">
    <property name="blank-on-ac" type="int" value="0"/>
    <property name="blank-on-battery" type="int" value="0"/>
    <property name="dpms-enabled" type="bool" value="false"/>
    <property name="inactivity-on-ac" type="uint" value="14"/>
    <property name="inactivity-on-battery" type="uint" value="14"/>
    <property name="sleep-mode" type="uint" value="1"/>
  </property>
</channel>
EOF
    chown -R "$USERNAME:$USERNAME" "$USER_HOME/.config"
fi

echo "=========================================================="
echo "Selesai untuk FreeBSD 15.1 (Intel)!"
echo "Langkah berikutnya: jalankan 'reboot'."
echo "Jika layar hitam setelah reboot, pindah ke TTY (Ctrl+Alt+F2)"
echo "dan jalankan perintah pemulihan di bawah ini."
echo "=========================================================="
