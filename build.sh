#!/bin/sh
# Baut Kernel + Initramfs + uImage fuer das ZyXEL NSA325 v2.
# Benoetigt (Debian/Ubuntu): gcc-arm-linux-gnueabi make bc bison flex libssl-dev cpio u-boot-tools wget xz-utils
# Aufruf: KVER=7.4-rc7 BUILD=123 ./build.sh   -> out/uImage, out/SHA256SUMS
set -eu
KVER=${KVER:-7.4-rc7}
BB_VER=${BB_VER:-1.37.0}
DB_VER=${DB_VER:-2025.88}
UB_VER=${UB_VER:-2025.10}
E2_VER=${E2_VER:-1.47.3}
RS_VER=${RS_VER:-3.5.2}
BUILD=${BUILD:-local}
CROSS=${CROSS:-arm-linux-gnueabi-}
J=$(nproc)
TOP=$(cd "$(dirname "$0")" && pwd)
W=$TOP/work; OUT=$TOP/out; R=$W/rootfs
mkdir -p "$W" "$OUT"; cd "$W"

fetch() { [ -f "$2" ] || wget -q -O "$2" "$1"; }

# --- BusyBox (statisch) ---
fetch https://busybox.net/downloads/busybox-$BB_VER.tar.bz2 bb.tar.bz2
[ -d busybox-$BB_VER ] || tar xjf bb.tar.bz2
( cd busybox-$BB_VER
  make -s defconfig
  sed -i 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/; s/^CONFIG_TC=y/# CONFIG_TC is not set/; s/^CONFIG_SHA1_HWACCEL=y/# CONFIG_SHA1_HWACCEL is not set/; s/^CONFIG_SHA256_HWACCEL=y/# CONFIG_SHA256_HWACCEL is not set/' .config
  printf '# CONFIG_SHA1_HWACCEL is not set\n# CONFIG_SHA256_HWACCEL is not set\n' >> .config
  sed -i 's/^# CONFIG_FLASH_ERASEALL is not set/CONFIG_FLASH_ERASEALL=y/; s/^# CONFIG_FLASHCP is not set/CONFIG_FLASHCP=y/' .config
  make -s oldconfig </dev/null >/dev/null
  make -s -j"$J" CROSS_COMPILE=$CROSS
  # Werkzeuge, ohne die Update, Einstellungs- und Paketspeicher nicht funktionieren
  for a in FLASH_ERASEALL NANDWRITE NANDDUMP UBIATTACH UBIMKVOL I2CGET I2CSET USLEEP HDPARM SENDMAIL CROND; do
    grep -qx "CONFIG_$a=y" .config || { echo "BusyBox ohne $a" >&2; exit 1; }; done )

# --- Dropbear (statisch, mit SSH-Client fuer den Verbund) ---
fetch https://matt.ucc.asn.au/dropbear/releases/dropbear-$DB_VER.tar.bz2 db.tar.bz2
[ -d dropbear-$DB_VER ] || tar xjf db.tar.bz2
( cd dropbear-$DB_VER
  # nur Schluessel-Anmeldung (die Weboberflaeche erlaubt keine SSH-Passwoerter)
  printf '#define DROPBEAR_SVR_PASSWORD_AUTH 0\n#define DROPBEAR_CLI_PASSWORD_AUTH 0\n' > localoptions.h
  [ -f Makefile ] || ./configure -q --host=${CROSS%-} --disable-zlib --enable-static --disable-lastlog --disable-utmp --disable-utmpx --disable-wtmp --disable-wtmpx
  make -s -j"$J" PROGRAMS="dropbear dbclient dropbearkey scp" MULTI=1 STATIC=1 )

# --- fw_printenv/fw_setenv aus U-Boot ---
fetch https://github.com/u-boot/u-boot/archive/refs/tags/v$UB_VER.tar.gz ub.tar.gz
[ -d u-boot-$UB_VER ] || tar xzf ub.tar.gz
( cd u-boot-$UB_VER
  make -s tools-only_defconfig
  make -s -j"$J" CROSS_COMPILE=$CROSS envtools HOSTLDFLAGS=-static )

# --- mke2fs und e2fsck fuer ext4 (BusyBox kann nur ext2) ---
fetch https://mirrors.edge.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/v$E2_VER/e2fsprogs-$E2_VER.tar.xz e2.tar.xz
[ -d e2fsprogs-$E2_VER ] || tar xJf e2.tar.xz
( cd e2fsprogs-$E2_VER
  [ -f Makefile ] || ./configure -q --host=${CROSS%-} --disable-nls --disable-uuidd --disable-fuse2fs --disable-debugfs --disable-imager --disable-resizer --disable-defrag --without-libarchive CFLAGS=-Os LDFLAGS=-static
  make -s -j"$J" libs; make -s -C misc mke2fs; make -s -C e2fsck e2fsck; ${CROSS}strip misc/mke2fs e2fsck/e2fsck )

# --- rsync fuer Sicherung und Spiegel ---
fetch https://download.samba.org/pub/rsync/src/rsync-$RS_VER.tar.gz rs.tar.gz
[ -d rsync-$RS_VER ] || tar xzf rs.tar.gz
( cd rsync-$RS_VER
  [ -f Makefile ] || ./configure -q --host=${CROSS%-} --disable-openssl --disable-xxhash --disable-zstd --disable-lz4 --disable-md2man --disable-iconv --disable-idn --disable-acl-support --disable-xattr-support --with-included-popt --with-included-zlib CFLAGS=-Os LDFLAGS=-static
  make -s -j"$J" rsync; ${CROSS}strip rsync )

# --- Root-Dateisystem ---
rm -rf "$R"; cp -a "$TOP/rootfs" "$R"
# Git speichert keine leeren Ordner: Einhaengepunkte hier anlegen
for d in proc sys dev tmp mnt opt root run var cfg; do mkdir -p "$R/$d"; done
make -s -C busybox-$BB_VER CROSS_COMPILE=$CROSS CONFIG_PREFIX="$R" install
install -m755 dropbear-$DB_VER/dropbearmulti "$R/bin/dropbearmulti"
for p in dropbear dbclient dropbearkey scp ssh; do ln -sf dropbearmulti "$R/bin/$p"; done
install -m755 u-boot-$UB_VER/tools/env/fw_printenv "$R/bin/fw_printenv"; ln -sf fw_printenv "$R/bin/fw_setenv"
rm -f "$R/sbin/mke2fs"; install -m755 e2fsprogs-$E2_VER/misc/mke2fs "$R/sbin/mke2fs"
rm -f "$R/sbin/e2fsck"; install -m755 e2fsprogs-$E2_VER/e2fsck/e2fsck "$R/sbin/e2fsck"; install -m755 rsync-$RS_VER/rsync "$R/usr/bin/rsync"
chmod 755 "$R/init" "$R/etc/rc.sh" "$R/etc/rc.shutdown" "$R/etc/udhcpc.sh" "$R"/www/cgi-bin/*
chmod 600 "$R/etc/shadow"; echo "$BUILD" > "$R/etc/zy-build"
for b in bin/busybox bin/dropbearmulti bin/fw_printenv sbin/mke2fs sbin/e2fsck usr/bin/rsync; do file -L "$R/$b" | grep -q 'statically linked' || { echo "$b ist nicht statisch gelinkt" >&2; exit 1; }; done
cat > "$W/initramfs.list" <<EOF
dir /dev 755 0 0
nod /dev/console 600 0 0 c 5 1
nod /dev/null 666 0 0 c 1 3
EOF

# --- Kernel ---
fetch https://git.kernel.org/torvalds/t/linux-$KVER.tar.gz linux.tar.gz
[ -d linux-$KVER ] || tar xzf linux.tar.gz
cd linux-$KVER
# U-Boot-Partition schreibschuetzen, alles andere (beide Kernel-Slots) bleibt beschreibbar
DT=$(grep -l 'label = "uboot";' arch/arm/boot/dts/marvell/kirkwood-nsa3*.dts* | head -1)
[ -n "$DT" ] || { echo "uboot-Partition im Device Tree nicht gefunden" >&2; exit 1; }
grep -A1 'label = "uboot";' "$DT" | grep -q read-only || sed -i '0,/label = "uboot";/s//label = "uboot";\n\t\t\tread-only;/' "$DT"
# Summer (MPP44) als Software-PWM, Strom fuer Platte 2 (GPIO 47) per LED-Klasse schaltbar statt fest an
N=arch/arm/boot/dts/marvell/kirkwood-nsa325.dts
grep -q zy-de-os "$N" || cat >> "$N" <<'EOF'
/* zy-de-os */
/delete-node/ &sata1_power;
/ {
	buzzer {
		compatible = "pwm-gpio";
		pinctrl-0 = <&pmx_buzzer>;
		pinctrl-names = "default";
		gpios = <&gpio1 12 GPIO_ACTIVE_HIGH>;
		#pwm-cells = <3>;
	};
	hdd2-power {
		compatible = "gpio-leds";
		led-hdd2-power {
			label = "nsa325:power:hdd2";
			gpios = <&gpio1 15 GPIO_ACTIVE_HIGH>;
			default-state = "on";
		};
	};
};
EOF
make -s ARCH=arm CROSS_COMPILE=$CROSS mvebu_v5_defconfig
sh "$TOP/kernel-options.sh" | while read -r o; do scripts/config $o; done
scripts/config --set-str INITRAMFS_SOURCE "$R $W/initramfs.list"
# Dateien gehoeren im Image root: Dropbear verweigert sonst den Schluessel in /root/.ssh
scripts/config --set-val INITRAMFS_ROOT_UID $(id -u) --set-val INITRAMFS_ROOT_GID $(id -g)
# einmal XZ ueber alles statt zweimal gzip, sonst wird der Slot (10 MB) zu knapp
scripts/config -d KERNEL_GZIP -e KERNEL_XZ -d INITRAMFS_COMPRESSION_GZIP -e INITRAMFS_COMPRESSION_NONE
make -s ARCH=arm CROSS_COMPILE=$CROSS olddefconfig
make -s -j"$J" ARCH=arm CROSS_COMPILE=$CROSS zImage marvell/kirkwood-nsa325.dtb
D=arch/arm/boot/dts/marvell/kirkwood-nsa325.dtb
scripts/dtc/dtc -q -I dtb -O dts "$D" | grep -q "nsa325:power:hdd2" || { echo "Device-Tree-Erweiterung fehlt" >&2; exit 1; }
for o in NTFS3_FS WIREGUARD PWM_GPIO I2C_CHARDEV QUOTA CRYPTO_USER_API_HASH; do grep -q "^CONFIG_$o=y" .config || { echo "CONFIG_$o fehlt" >&2; exit 1; }; done
cat arch/arm/boot/zImage "$D" > "$W/zImage.dtb"
cp .config "$OUT/kernel.config"

# Ladeadresse 0x02000040: U-Boot liest nach 0x02000000, die Daten liegen direkt dahinter (kein Kopieren,
# das Stock-U-Boot bei 0x600000 wird nicht ueberschrieben)
mkimage -A arm -O linux -T kernel -C none -a 0x02000040 -e 0x02000040 -n "Zy-DE-OS $BUILD" -d "$W/zImage.dtb" "$OUT/uImage" >/dev/null
s=$(wc -c < "$OUT/uImage"); [ "$s" -lt 10485760 ] || { echo "uImage zu gross: $s" >&2; exit 1; }
cd "$OUT"; sha256sum uImage > SHA256SUMS; ls -l uImage; cat SHA256SUMS
