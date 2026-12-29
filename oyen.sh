#!/bin/sh
# Banana Pi BPI-R4 Pro 8X | OpenWrt FIT | SDX75 | BusyBox ash
# https://github.com/Ace1337z/bpi-r4-pro-sdx75-openwrt/releases/tag/snapshot-20261227-8
# Hanya sysupgrade pada storan aktif. Tiada arahan tulis terus ke bootloader.
set -eu
umask 077
export LC_ALL=C
BOARD='bananapi,bpi-r4-pro-8x'
TAG='snapshot-20261227-8'
ASSET='openwrt-mediatek-filogic-bananapi_bpi-r4-pro-8x-squashfs-sysupgrade.itb'
URL="https://github.com/Ace1337z/bpi-r4-pro-sdx75-openwrt/releases/download/$TAG/$ASSET"
SHA256='e03f6d99a896b0ec0cb971c11149ef892cb01524248e95bf798caba0094e2394'
IMAGE_BYTES=22806810
DT=/sys/firmware/devicetree/base
work=
source_file=
reset=no

say() { printf '%s\n' "$*" >&2; }
die() { say "RALAT  $*"; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "Arahan $1 tiada."; }
help_text() {
    cat <<'HELP'
BPI-R4 Pro 8X • Ace1337z SDX75 • OpenWrt snapshot-20261227-8

Dari SSH pada router sebagai root
  sh /tmp/flash-r4-8x.sh info           Semak papan dan storan aktif
  sh /tmp/flash-r4-8x.sh check          Muat turun dan uji tanpa flash
  sh /tmp/flash-r4-8x.sh flash          Upgrade dan kekalkan konfigurasi
  sh /tmp/flash-r4-8x.sh flash --reset  Upgrade dan padam konfigurasi
  sh /tmp/flash-r4-8x.sh modem          Lihat PCIe, overlay dan ModemManager

Tanpa internet pada router, salin fail .itb keluaran ini ke /tmp, kemudian
  sh /tmp/flash-r4-8x.sh flash --file /tmp/r4.itb
Pilihan --file dan --reset juga boleh digunakan bersama check.

Dari Termux atau PC dengan ssh dan tar, masukkan IP sebenar router
  sh flash-r4-8x.sh ssh 192.168.1.1
Mod ssh menyimpan sandaran dalam $HOME pada klien sebelum sesi upgrade.
Tambah --reset hanya jika mahu padam konfigurasi. SSH akan terputus.
Gunakan sambungan LAN tempatan dan kuasa stabil. Sediakan media pemulihan.
HELP
}

cleanup() {
    if [ -n "$work" ]; then
        rm -f "$work/firmware.itb" "$work/meta.json"
        rmdir "$work" 2>/dev/null || :
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# Pilihan dari klien. Satu sesi untuk salin skrip dan ambil sandaran,
# satu sesi TTY supaya kata laluan dan pengesahan tidak perlu disimpan.
from_client() {
    case "$#" in 1|2) ;; *) die "Guna ssh IP_ROUTER [--reset]." ;; esac
    host=$1
    case "$host" in ''|-*|*[!a-zA-Z0-9.-]*) die "Masukkan IPv4 atau nama hos sahaja." ;; esac
    case "${2:-}" in --reset|'') opt=${2:-} ;; *) die "Pilihan ssh tidak sah." ;; esac
    if [ ! -t 0 ] || [ ! -t 1 ]; then die "Buka terminal interaktif untuk SSH."; fi
    [ -r "$0" ] || die "Jalankan fail skrip yang disimpan pada klien."
    for x in ssh tar mktemp; do need "$x"; done
    dest=$(mktemp -d "$HOME/R4-8X-backup-XXXXXX") || die "Gagal buat folder sandaran dalam HOME."
    remote="/tmp/${dest##*/}"
    case "$remote" in /tmp/R4-8X-backup-??????) ;; *) die "Nama folder tidak sah." ;; esac
    say "Semak identiti hos SSH root@$host. Mengambil sandaran konfigurasi..."
    if ! ssh -T "root@$host" "umask 077 && mkdir '$remote' && cd '$remote' && cat > flash-r4-8x.sh && sh ./flash-r4-8x.sh backup" < "$0" > "$dest/config.part"; then
        die "Sesi sandaran gagal. Tiada flash dimulakan."
    fi
    if [ ! -s "$dest/config.part" ] || ! tar -tzf "$dest/config.part" >/dev/null; then
        die "Sandaran SSH rosak. Tiada flash dimulakan."
    fi
    mv "$dest/config.part" "$dest/config.tar.gz"
    say "Sandaran pada klien  $dest/config.tar.gz"
    say "Fail ini mengandungi maklumat sulit. Simpan dalam folder peribadi."
    # opt telah dihadkan kepada rentetan kosong atau --reset.
    rc=0
    ssh -t "root@$host" "cd '$remote' && R4_LOCAL_COPY=yes sh ./flash-r4-8x.sh flash $opt" || rc=$?
    if [ "$rc" = 255 ]; then
        say "SSH terputus. Jika flash sudah bermula, tunggu reboot. Semak semula sebelum cuba lagi."
    fi
    exit "$rc"
}

check_board() {
    [ "$(id -u)" = 0 ] || die "Jalankan sebagai root melalui SSH pada router OpenWrt."
    if [ ! -r /etc/openwrt_release ] || [ ! -r /tmp/sysinfo/board_name ]; then
        die "OpenWrt tidak dikesan. Dari Termux atau PC guna mod ssh."
    fi
    found=$(cat /tmp/sysinfo/board_name)
    [ "$found" = "$BOARD" ] || die "Papan '$found' ditolak. Skrip ini khusus untuk BPI-R4 Pro 8X."
    if [ ! -r "$DT/compatible" ] || ! tr '\000' '\n' < "$DT/compatible" | grep -Fxq "$BOARD"; then
        die "Device tree tidak mengesahkan papan Pro 8X."
    fi
    grep -qx "DISTRIB_TARGET='mediatek/filogic'" /etc/openwrt_release ||
        die "Target OpenWrt semasa berbeza daripada mediatek/filogic."
}

# Gunakan pengesan storan OpenWrt dalam subshell. Jangan ubah CI_METHOD
# untuk sysupgrade. Hanya terima volume FIT atau partition production.
active_storage() (
    set +u
    unset CI_METHOD CI_KERNPART CI_UBIPART CI_KERNVOLID EMMC_KERN_DEV
    # shellcheck disable=SC1091
    . /lib/upgrade/fit.sh
    export_fitblk_bootdev || exit 1
    case "$CI_METHOD" in
        ubi)
            [ "$CI_UBIPART" = ubi ] && [ "$CI_KERNPART" = fit ] || exit 1
            echo 'SPI-NAND (ubi/fit)' ;;
        emmc)
            part=${EMMC_KERN_DEV#/dev/}
            case "$part" in mmcblk[0-9]p[0-9]*) ;; *) exit 1 ;; esac
            disk=${part%p*}
            grep -qx 'PARTNAME=production' "/sys/class/block/$part/uevent" || exit 1
            blocks=$(cat "/sys/class/block/$part/size") || exit 1
            [ "$blocks" -ge "$(( (IMAGE_BYTES + 511) / 512 + 8 ))" ] || exit 1
            case "$(cat "/sys/class/block/$disk/device/type")" in
                MMC) echo "eMMC ($EMMC_KERN_DEV)" ;;
                SD) echo "microSD ($EMMC_KERN_DEV)" ;;
                *) exit 1 ;;
            esac ;;
        *) exit 1 ;;
    esac
)

preflight() {
    check_board
    if [ ! -x /sbin/sysupgrade ] || [ ! -x /usr/libexec/validate_firmware_image ] ||
        ! grep -q -- '--test' /sbin/sysupgrade; then
        die "Sistem ini tiada sysupgrade dengan ujian imej OpenWrt."
    fi
    if [ ! -r /lib/upgrade/fit.sh ] || [ ! -d /sys/class/block/fit0 ] ||
        [ ! -r "$DT/chosen/rootdisk" ] || ! grep -Fq "$BOARD" /lib/upgrade/platform.sh ||
        ! grep -q 'fit_do_upgrade' /lib/upgrade/platform.sh; then
        die "Susun atur FIT OpenWrt 8X tidak disahkan. Jangan paksa flash pada firmware vendor atau recovery."
    fi
    active_storage || die "Tidak dapat pastikan sasaran aktif ialah volume ubi/fit atau partition production."
}

show_modem() {
    check_board
    say "Overlay PCIe semasa dalam persekitaran U-Boot, jika boleh dibaca"
    if command -v fw_printenv >/dev/null 2>&1; then
        fw_printenv bootconf_extra 2>/dev/null || say "bootconf_extra tidak dapat dibaca."
    fi
    if command -v lspci >/dev/null 2>&1; then
        lspci -nn | grep -i '17cb:0309' || say "SDX75 17cb:0309 belum dikesan pada PCIe."
    else
        say "lspci tiada."
    fi
    if command -v mmcli >/dev/null 2>&1; then mmcli -L || say "Semak servis ModemManager."
    else say "mmcli tiada."; fi
    say "Semak slot CN15 atau CN18 jika perlu. Skrip ini tidak mengubah overlay."
}

verify_image() {
    checksum=$(sha256sum < "$img") || die "Tidak dapat membaca imej."
    [ "${checksum%% *}" = "$SHA256" ] || die "SHA-256 salah. Imej rosak, model lain atau keluaran lain."
}

prepare_image() {
    free_kib=$(df -k /tmp | awk 'END {print $(NF-2)}')
    [ "${free_kib:-0}" -ge 65536 ] || die "Sediakan sekurang-kurangnya 64 MiB kosong dalam /tmp."
    work=$(mktemp -d /tmp/r4fw.XXXXXX) || die "Gagal buat folder sementara."
    img="$work/firmware.itb"
    if [ -n "$source_file" ]; then
        [ -f "$source_file" ] || die "Fail imej tempatan tiada."
        [ "$(wc -c < "$source_file")" -eq "$IMAGE_BYTES" ] || die "Saiz fail tidak sepadan dengan keluaran 8X ini."
        cat < "$source_file" > "$img" || die "Gagal menyalin imej."
    else
        say "Memuat turun $ASSET daripada Ace1337z..."
        if command -v curl >/dev/null 2>&1; then
            curl -q -fL --proto '=https' --proto-redir '=https' --connect-timeout 20 \
                --max-time 600 --retry 2 -o "$img" "$URL" ||
                die "Muat turun gagal. Cuba --file dengan $URL"
        else
            need wget
            wget -O "$img" "$URL" || die "Semak masa, CA dan internet atau gunakan --file dengan $URL"
        fi
    fi
    verify_image
    say "SHA-256 OK  $SHA256"
    fwtool -q -i "$work/meta.json" "$img" || die "Metadata OpenWrt tiada atau rosak."
    supported=$(jsonfilter -i "$work/meta.json" -e '@.supported_devices[*]') || die "Metadata papan rosak."
    target=$(jsonfilter -i "$work/meta.json" -e '@.version.target') || die "Metadata target rosak."
    [ "$supported" = "$BOARD" ] || die "Imej tidak sepadan dengan papan."
    [ "$target" = mediatek/filogic ] || die "Target imej tidak sepadan."
    say "Metadata OK  $supported  $target"
}

backup_config() {
    backupdir=$(mktemp -d /tmp/r4backup.XXXXXX) || die "Gagal buat folder sandaran."
    backup="$backupdir/config.tar.gz"
    if ! /sbin/sysupgrade -b "$backup" >&2 || [ ! -s "$backup" ] || ! tar -tzf "$backup" >/dev/null; then
        rm -f "$backup"
        rmdir "$backupdir" || :
        die "Sandaran konfigurasi gagal. Flash dibatalkan."
    fi
    chmod 600 "$backup"
}

confirm_flash() {
    say "Sandaran konfigurasi sementara  $backup"
    say "Sandaran di /tmp hilang selepas reboot. Pastikan salinan luar router sudah disimpan."
    if [ "${R4_LOCAL_COPY:-}" = yes ]; then
        say "Satu salinan sudah disimpan dalam folder peribadi pada klien SSH."
    else
        say "Salin dari terminal kedua pada telefon atau PC. Ganti IP_ROUTER dengan IP sebenar."
        say "  (umask 077 && ssh root@IP_ROUTER 'cat $backup' > ~/r4-${backupdir##*.}.tar.gz)"
    fi
    say "Sasaran  $storage  |  $TAG"
    say "Pakej tambahan mungkin perlu dipasang semula. Pastikan bekalan kuasa stabil."
    if [ "$reset" = yes ]; then
        phrase='RESET 8X'
        say "AMARAN  Konfigurasi dipadam. Selepas reboot cuba LAN 192.168.1.1 dan tetapkan kata laluan."
    else
        phrase='FLASH 8X'
        say "Konfigurasi dikekalkan melalui sysupgrade. IP dan akses SSH mungkin berubah."
    fi
    printf 'Taip %s untuk teruskan. Tekan Enter untuk batal > ' "$phrase" >&2
    IFS= read -r reply || die "Tiada pengesahan. Dibatalkan."
    [ "$reply" = "$phrase" ] || die "Dibatalkan. Tiada flash."
}

mode=${1:-check}
if [ "$#" -gt 0 ]; then shift; fi
case "$mode" in
    help|-h|--help) help_text; exit 0 ;;
    ssh) from_client "$@" ;;
    check|flash)
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --reset)
                    [ "$reset" = no ] || die "Pilihan --reset berulang."
                    reset=yes ;;
                --file)
                    [ -z "$source_file" ] || die "Gunakan satu fail sahaja."
                    [ -n "${2:-}" ] || die "Berikan laluan selepas --file."
                    source_file=$2
                    shift ;;
                *) die "Pilihan tidak dikenali. Guna help." ;;
            esac
            shift
        done ;;
    info|modem|backup) [ "$#" -eq 0 ] || die "Pilihan berlebihan." ;;
    *) help_text >&2; exit 2 ;;
esac

PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
unset CI_METHOD CI_KERNPART CI_UBIPART CI_KERNVOLID EMMC_KERN_DEV
if [ "$mode" = modem ]; then show_modem; exit 0; fi
storage=$(preflight) || exit 1
say "Papan  $BOARD  |  Storan aktif  $storage"
grep '^DISTRIB_DESCRIPTION=' /etc/openwrt_release >&2 || :
if [ "$mode" = info ]; then exit 0; fi
if [ "$mode" = flash ]; then
    [ -t 0 ] || die "Pengesahan perlukan sesi SSH interaktif. Guna ssh -t."
fi
for tool in mktemp tar flock; do need "$tool"; done
exec 9>>/var/lock/r4-8x-upgrade.lock
flock -n 9 || die "Satu lagi proses skrip ini sedang berjalan."
if [ "$mode" = backup ]; then
    [ ! -t 1 ] || die "Sandaran binari hanya untuk saluran SSH."
    backup_config
    cat "$backup"
    rm -f "$backup"
    rmdir "$backupdir"
    exit 0
fi

for tool in sha256sum fwtool jsonfilter; do need "$tool"; done
say "Keluaran  $TAG  |  OpenWrt SNAPSHOT r0-1e70056"
prepare_image
if [ "$reset" = yes ]; then set -- -n; else set --; fi
say "Menguji keserasian dengan sysupgrade -T..."
/sbin/sysupgrade -T "$@" "$img" || die "OpenWrt menolak imej atau konfigurasi. Jangan paksa flash."
if [ "$mode" = check ]; then
    say "LULUS  Ujian sysupgrade selesai. Tiada flash atau reboot."
    exit 0
fi
backup_config
confirm_flash
again=$(preflight) || exit 1
[ "$again" = "$storage" ] || die "Storan aktif telah berubah. Flash dibatalkan."
verify_image
say "Menyerahkan imej kepada sysupgrade. SSH akan terputus. Jangan putuskan kuasa."
# exec mengekalkan imej di /tmp untuk peringkat kedua sysupgrade.
exec /sbin/sysupgrade "$@" "$img"
