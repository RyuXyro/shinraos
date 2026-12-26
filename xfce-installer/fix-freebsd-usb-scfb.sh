#!/bin/sh
# ==========================================================
# SKRIP PEMULIHAN & STABILISASI FREEBSD 15.1 (INTEL + USB SSD)
# Kasus: USB JMicron (Orico transparan) & seluruh hub detached
#        saat LightDM / i915kms dijalankan, serta error swap da1p3.
# ==========================================================
set -u

# --- KONFIGURASI ---
BACKUP_SUFFIX=".bak-$(date +%Y%m%d-%H%M%S)"
ENABLE_LIGHTDM_NOW="no"   # Ubah ke "yes" jika ingin langsung menyalakan LightDM setelah reboot

if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] Jalankan skrip ini sebagai root!"
    exit 1
fi

echo "=========================================================="
echo "Memulai perbaikan otomatis FreeBSD (USB Quirk + SCFB + Swap)"
echo "=========================================================="

# ==========================================================
# 1. MATIKAN SEMENTARA i915kms & ATUR LIGHTDM
# ==========================================================
echo "[1/5] Mengamankan /etc/rc.conf (lepas i915kms dari kld_list)..."
cp /etc/rc.conf "/etc/rc.conf${BACKUP_SUFFIX}"

# Hapus i915kms dari kld_list agar tidak memicu GPU/PCIe/USB reset saat boot
CURRENT_KLD=$(sysrc -n kld_list 2>/dev/null || true)
NEW_KLD=""
for mod in $CURRENT_KLD; do
    if [ "$mod" != "i915kms" ] && [ "$mod" != "/boot/modules/i915kms.ko" ]; then
        NEW_KLD="${NEW_KLD} ${mod}"
    fi
done
NEW_KLD=$(echo "$NEW_KLD" | xargs)
sysrc kld_list="$NEW_KLD"

if [ "$ENABLE_LIGHTDM_NOW" = "yes" ]; then
    sysrc lightdm_enable="YES"
    echo "[OK] lightdm_enable disetel ke YES."
else
    sysrc lightdm_enable="NO"
    echo "[OK] lightdm_enable disetel ke NO (aman untuk uji stabilitas di TTY terlebih dahulu)."
fi

# ==========================================================
# 2. TAMBAHKAN QUIRKS USB JMICRON & MATIKAN POWER SAVE xHCI
# ==========================================================
echo "[2/5] Menambahkan tunable USB & quirks JMicron ke /boot/loader.conf..."
touch /boot/loader.conf
cp /boot/loader.conf "/boot/loader.conf${BACKUP_SUFFIX}"

add_loader_line() {
    key="$1"
    val="$2"
    if grep -qE "^${key}=" /boot/loader.conf; then
        echo "  [SKIP] ${key} sudah ada di /boot/loader.conf"
    else
        echo "${key}=\"${val}\"" >> /boot/loader.conf
        echo "  [ADD]  ${key}=\"${val}\""
    fi
}

# Hindari suspend wait / link power management yang memutus SSD eksternal
add_loader_line "hw.usb.no_suspend_wait" "1"
add_loader_line "hw.usb.xhci.use_polling" "0"

# Quirk umum chip bridge JMicron (0x152d) pada enclosure Orico transparan
add_loader_line "hw.usb.quirk.0" "0x152d 0x0578 0 0xffff UQ_MSC_NO_SYNC_CACHE"
add_loader_line "hw.usb.quirk.1" "0x152d 0x0583 0 0xffff UQ_MSC_NO_SYNC_CACHE"
add_loader_line "hw.usb.quirk.2" "0x152d 0x1561 0 0xffff UQ_MSC_NO_SYNC_CACHE"

# ==========================================================
# 3. ALIHKAN XORG KE DRIVER FALLBACK SCFB (UEFI FRAMEBUFFER)
# ==========================================================
echo "[3/5] Mengonfigurasi Xorg agar menggunakan driver scfb..."
mkdir -p /usr/local/etc/X11/xorg.conf.d

cat << 'EOF' > /usr/local/etc/X11/xorg.conf.d/20-intel-fallback.conf
Section "Device"
    Identifier "IntelFallback"
    Driver     "scfb"
EndSection
EOF
echo "[OK] File /usr/local/etc/X11/xorg.conf.d/20-intel-fallback.conf berhasil dibuat."

# ==========================================================
# 4. PERBAIKI ERROR SWAP (/dev/da1p3 -> /dev/da0p3 atau /dev/gpt/...)
# ==========================================================
echo "[4/5] Memeriksa & memperbaiki entri swap di /etc/fstab..."
cp /etc/fstab "/etc/fstab${BACKUP_SUFFIX}"

if grep -qE '^/dev/da1p3[[:space:]]' /etc/fstab; then
    if [ -e /dev/da0p3 ]; then
        sed -i '' 's|^/dev/da1p3|/dev/da0p3|' /etc/fstab
        echo "[OK] /dev/da1p3 diubah menjadi /dev/da0p3 di /etc/fstab."
    else
        sed -i '' 's|^/dev/da1p3|# /dev/da1p3|' /etc/fstab
        echo "[WARN] /dev/da0p3 tidak ditemukan; baris /dev/da1p3 dikomentari agar tidak error saat boot."
    fi
else
    echo "[OK] Tidak ditemukan entri /dev/da1p3 yang bermasalah di /etc/fstab."
fi

# ==========================================================
# 5. PASTIKAN LAYANAN DASAR XFCE/DBUS AKTIF & VERIFIKASI
# ==========================================================
echo "[5/5] Memeriksa layanan dasar..."
sysrc dbus_enable="YES"
sysrc hald_enable="NO"

echo "=========================================================="
echo "SELESAI! File cadangan dibuat dengan akhiran: ${BACKUP_SUFFIX}"
echo ""
echo "Langkah selanjutnya:"
echo "1. Jalankan perintah: reboot"
echo "2. Setelah masuk ke prompt login:, masuk sebagai user biasa Anda."
echo "3. Pastikan USB (SSD, keyboard, mouse) stabil tanpa 'detached'."
echo "4. Uji desktop secara manual dengan perintah:"
echo "      startxfce4"
echo "5. Jika XFCE dengan scfb sudah lancar dan stabil, aktifkan lagi LightDM:"
echo "      sudo sysrc lightdm_enable=\"YES\""
echo "=========================================================="
