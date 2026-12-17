# Gemeinsame Funktionen fuer init und Weboberflaeche (busybox sh)
CFG=/cfg/nsa325.conf
klog() { echo "nsa325: $*" > /dev/kmsg 2>/dev/null; }
cfg_load() { . /etc/nsa325.defaults; [ -f $CFG ] && . $CFG; }
# Wert pruefen: nur harmlose Zeichen, damit die Datei sicher per "." geladen werden kann
cfg_ok() { case "$1" in *[!A-Za-z0-9._:/@,+=?\&%~\ -]*) return 1;; esac; }
cfg_set() { # key value
  case "$1" in *[!A-Z0-9_]*|"") return 1;; esac
  cfg_ok "$2" || return 1
  mkdir -p /cfg; touch $CFG
  grep -v "^$1=" $CFG > $CFG.new; echo "$1=\"$2\"" >> $CFG.new; mv $CFG.new $CFG; sync
}
cfg_persistent() { grep -q " /cfg ubifs " /proc/mounts; }
mtdnum() { grep "\"$1\"" /proc/mtd | cut -d: -f1 | tr -d mtd; }

# Einstellungsspeicher: UBIFS auf der freien NAND-Partition rootfs2
cfg_mount() {
  n=$(mtdnum rootfs2); [ -n "$n" ] || return 1
  [ -e /dev/ubi0 ] || ubiattach -m "$n" -d 0 /dev/ubi_ctrl >/dev/null 2>&1 || return 1
  [ -e /dev/ubi0_0 ] || return 1
  mount -t ubifs ubi0:cfg /cfg 2>/dev/null
}
cfg_format() { # loescht rootfs2 und legt UBIFS an
  n=$(mtdnum rootfs2); [ -n "$n" ] || return 1
  umount /cfg 2>/dev/null; ubidetach -m "$n" /dev/ubi_ctrl 2>/dev/null
  cp $CFG /tmp/nsa325.conf.bak 2>/dev/null
  flash_eraseall -q /dev/mtd$n || return 1
  ubiattach -m "$n" -d 0 /dev/ubi_ctrl || return 1
  ubimkvol /dev/ubi0 -N cfg -m || return 1
  mount -t ubifs ubi0:cfg /cfg || return 1
  [ -f /tmp/nsa325.conf.bak ] && cp /tmp/nsa325.conf.bak $CFG; sync
}
# Paketspeicher /opt: UBIFS auf rootfs1 (48 MB, frueher Original-Firmware), unabhaengig von der Datenplatte
opt_mount() { n=$(mtdnum rootfs1); [ -n "$n" ] || return 1
  [ -e /dev/ubi1 ] || ubiattach -m "$n" -d 1 /dev/ubi_ctrl >/dev/null 2>&1 || return 1
  [ -e /dev/ubi1_0 ] && mount -t ubifs ubi1:opt /opt 2>/dev/null; }
opt_format() { n=$(mtdnum rootfs1); [ -n "$n" ] || return 1
  # rootfs1 gehoert zur Original-Firmware, solange Slot 1 sie noch startet
  dd if=/dev/mtd$(mtdnum kernel_1) bs=64 count=1 2>/dev/null | grep -q Zy-DE-OS || return 2
  umount /opt 2>/dev/null; ubidetach -d 1 /dev/ubi_ctrl 2>/dev/null
  flash_eraseall -q /dev/mtd$n && ubiattach -m "$n" -d 1 /dev/ubi_ctrl && ubimkvol /dev/ubi1 -N opt -m && mount -t ubifs ubi1:opt /opt && cfg_set OPT_STORE nand; }

# --- Hardware ---
apply_cpu() { echo "$CPU_GOV" > /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null; }
spin_val() { m=${1:-0}; [ "$m" -le 0 ] && { echo 0; return; }; [ "$m" -le 20 ] && { echo $((m*12)); return; }; v=$((240+(m+29)/30)); [ $v -gt 251 ] && v=251; echo $v; }
apply_spindown() { v=$(spin_val "$SPINDOWN_MIN"); for d in /dev/sd?; do [ -b "$d" ] && hdparm -S "$v" "$d" >/dev/null 2>&1; done; }
led() { echo "$2" > "/sys/class/leds/$1/trigger" 2>/dev/null; }
apply_leds() {
  for l in /sys/class/leds/*; do case $l in *:power:*) continue;; esac; echo none > $l/trigger 2>/dev/null; echo 0 > $l/brightness 2>/dev/null; done
  led nsa325:green:sys "$LED_SYS"
  led nsa325:green:hdd1 "$LED_HDD"; led nsa325:green:hdd2 "$LED_HDD"
  led nsa325:green:usb usbport 2>/dev/null
}
mac_ok() { echo "$1" | grep -qE '^[0-9a-f][02468ace](:[0-9a-f]{2}){5}$' && [ "$1" != 00:00:00:00:00:00 ]; }  # Unicast, klein
apply_net() {
  hostname "$HOSTNAME"; echo "$HOSTNAME" > /etc/hostname
  [ -n "$MAC" ] && mac_ok "$MAC" && { ip link set eth0 down; ip link set eth0 address "$MAC" && klog "MAC geaendert: $MAC"; }
  ip link set lo up; ip link set eth0 up
  killall udhcpc 2>/dev/null
  if [ "$NET_MODE" = static ]; then
    ip -4 addr flush dev eth0; ip addr add "$NET_IP" dev eth0; ip route replace default via "$NET_GW"
    echo "nameserver $NET_DNS" > /etc/resolv.conf
  else
    udhcpc -b -q -i eth0 -x hostname:"$HOSTNAME" -s /etc/udhcpc.sh >/dev/null 2>&1 &
  fi
}
apply_time() { export TZ; echo "$TZ" > /etc/TZ; hwclock -s -u 2>/dev/null; ( sleep 20; ntpd -q -n -p "$NTP" >/dev/null 2>&1 && hwclock -w -u ) & }

# --- Platten ---
# MOUNTS="sda1:rw sdb3:ro"; nicht gelistete Partitionen werden nur lesend eingehaengt
mount_mode() { for e in $MOUNTS; do [ "${e%%:*}" = "$1" ] && { echo "${e#*:}"; return; }; done; echo ro; }
mount_all() {
  for p in /sys/block/sd?/sd??*; do [ -e "$p" ] || continue; d=${p##*/}
    grep -q " /mnt/$d " /proc/mounts && continue
    t=$(blkid /dev/$d 2>/dev/null | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p')
    case "$t" in ext2|ext3|ext4|vfat|exfat|xfs|btrfs) ;; *) continue;; esac
    m=$(mount_mode $d); [ "$m" = off ] && continue
    mkdir -p /mnt/$d; mount -t "$t" -o "$m",noatime /dev/$d /mnt/$d 2>/dev/null && klog "$d ($t) $m eingehaengt"
  done
  [ -n "$DATA_DEV" ] && grep -q " /mnt/$DATA_DEV " /proc/mounts && ! grep -q " /mnt/data " /proc/mounts && { mkdir -p /mnt/data; mount --bind /mnt/$DATA_DEV /mnt/data; }
  if [ "$OPT_STORE" != nand ] && [ "$OPT_ON_DATA" = 1 ] && grep -q " /mnt/data .*rw," /proc/mounts; then mkdir -p /mnt/data/opt; mount --bind /mnt/data/opt /opt; fi
}

# --- Dienste ---
start_base_services() {
  if [ "$SSH" = 1 ] && [ -x /bin/dropbearmulti ]; then
    mkdir -p /cfg/dropbear /root/.ssh 2>/dev/null || mkdir -p /tmp/dropbear
    K=/cfg/dropbear; cfg_persistent || K=/tmp/dropbear
    mkdir -p $K
    [ -f $K/host_ed25519 ] || dropbearkey -t ed25519 -f $K/host_ed25519 >/dev/null 2>&1
    [ -f /cfg/authorized_keys ] && cp /cfg/authorized_keys /root/.ssh/authorized_keys
    [ -f /etc/dropbear/authorized_keys ] && cat /etc/dropbear/authorized_keys >> /root/.ssh/authorized_keys
    pidof dropbear >/dev/null || dropbear -r $K/host_ed25519 -p 22
  fi
  [ "$TELNET" = 1 ] && ! pidof telnetd >/dev/null && telnetd -l /bin/sh
}
start_web() {
  echo "E404:/www/index.html" > /etc/httpd.conf
  killall httpd 2>/dev/null; httpd -h /www -p "$WEB_PORT" -c /etc/httpd.conf
}
start_opt() { [ -x /opt/etc/init.d/rc.unslung ] && /opt/etc/init.d/rc.unslung start >/tmp/opt-start.log 2>&1 & }

# Tasten: Power = herunterfahren, Reset = neu starten (konfigurierbar)
btn_action() { case "$1" in poweroff) klog "Taste: poweroff"; nas_poweroff;; reboot) klog "Taste: reboot"; reboot;; stock) fw_setenv bootcmd 'run bootcmd_stock'; reboot;; usbcopy) usb_copy &;; esac; }
buttons() {
  ev=$(grep -lE "gpio.keys" /sys/class/input/event*/device/name 2>/dev/null | head -1 | sed 's#.*/\(event[0-9]*\)/.*#\1#')
  [ -n "$ev" ] || return
  ( while :; do
      [ -c /dev/input/$ev ] || { sleep 30; continue; }
      e=$(dd if=/dev/input/$ev bs=16 count=1 2>/dev/null | od -An -tu2 | tr -s ' \n' '  ')
      [ -n "$e" ] || { sleep 5; continue; }
      set -- $e
      # input_event (32 bit): sec(2x u16) usec(2x u16) type code value(2x u16)
      [ "$5" = 1 ] && [ "$7" = 1 ] || continue
      case "$6" in 116) btn_action "$BTN_POWER";; 408) btn_action "$BTN_RESET";; 133) btn_action "$BTN_COPY";; esac
    done ) &
}

# Netzwerk-Konsole erst nach dem Start einrichten (Kernel-Log per UDP an NETCON_HOST:6666)
netcon_start() {
  [ -n "$NETCON_HOST" ] || return
  ( i=0; while [ $i -lt 30 ]; do ip4=$(ip -4 -o addr show eth0 | awk '{print $4}' | cut -d/ -f1 | head -1); [ -n "$ip4" ] && break; sleep 1; i=$((i+1)); done
    [ -n "$ip4" ] || exit
    grep -q " /sys/kernel/config " /proc/mounts || mount -t configfs none /sys/kernel/config
    n=/sys/kernel/config/netconsole/nc; mkdir -p $n || exit
    echo eth0 > $n/dev_name; echo "$ip4" > $n/local_ip; echo "$NETCON_HOST" > $n/remote_ip
    echo 6666 > $n/remote_port; echo ff:ff:ff:ff:ff:ff > $n/remote_mac; echo 1 > $n/enabled
    klog "netconsole an $NETCON_HOST:6666 aktiv" ) &
}
ddns_loop() { while :; do cfg_load
  [ -n "$DDNS_URL" ] && { r=$(wget -q -T 20 -O - "$DDNS_URL" 2>&1 | head -c 200); [ "$r" != "$DDNS_LAST" ] && klog "ddns: $r"; DDNS_LAST=$r; echo "$(date '+%F %T') $r" > /tmp/ddns.status; }
  sleep $(( ${DDNS_MIN:-10} * 60 )); done; }

# --- Benachrichtigung: E-Mail ueber BusyBox sendmail (SMTP mit TLS ueber Port 465 braucht ssl_client) ---
notify() { # betreff text
  klog "alarm: $1"; [ "$BEEP" = 1 ] && beep_nas 200 3 &
  [ -n "$MAIL_TO" ] && [ -n "$MAIL_SMTP" ] || return 0
  { printf 'Subject: [%s] %s\nFrom: %s\nTo: %s\n\n%s\n' "$(hostname)" "$1" "${MAIL_FROM:-$MAIL_USER}" "$MAIL_TO" "$2"; } |
    sendmail -S "$MAIL_SMTP" ${MAIL_USER:+-au"$MAIL_USER"} ${MAIL_PASS:+-ap"$MAIL_PASS"} -f "${MAIL_FROM:-$MAIL_USER}" "$MAIL_TO" 2>/dev/null
}

# --- Temperatur: SoC-Sensor (kirkwood-thermal) oder hwmon; Warnung = rote LED blinkt + Mail, Grenze = herunterfahren ---
# --- Gehaeuse-Controller (MCU, I2C 0x0a), Protokoll aus der Original-Firmware (zyshd, app_wd):
# Register 7 = Temperatur in Grad C, Register 8 = Luefter (Rohwert), Befehl = Wort (wert<<8 | nummer) nach Register 0x0a:
# 6 = Wake-on-LAN, 7 = nach Stromausfall einschalten. Den Luefter regelt der Controller selbst.
mcu_get() { v=$(i2cget -y 0 0x0a $1 b 2>/dev/null) || return 1; echo $((v)); }
mcu_cmd() { i2cset -y 0 0x0a 0x0a $(printf "0x%02x%02x" $2 $1) w 2>/dev/null; }  # nummer wert
fan_raw() { v=$(mcu_get 8) && [ "$v" -lt 255 ] && echo $v; }
temp_now() { for s in /sys/class/thermal/thermal_zone*/temp /sys/class/hwmon/hwmon*/temp1_input; do [ -r "$s" ] && { echo $(( $(cat $s) / 1000 )); return; }; done
  v=$(mcu_get 7) && [ "$v" -gt 0 ] && [ "$v" -le 110 ] && echo $v; }  # 0xff = keine Antwort, nie als Hitze werten
# Ausschalten: bei "former" vorher das Einschalten nach Stromausfall abstellen (Original-Verhalten)
nas_poweroff() { [ "${PWR_RESTORE:-former}" = former ] && mcu_cmd 7 0; poweroff; }
temp_guard() { warned=; hot=0; fanw=; sleep 120; while :; do cfg_load; t=$(temp_now); [ -n "$t" ] || { sleep 60; continue; }
  f=$(fan_raw); if [ "$f" = 0 ] && [ "$t" -ge 45 ]; then [ -n "$fanw" ] || notify "Luefter steht bei ${t} C" ""; fanw=1; else fanw=; fi
  if [ "$t" -ge "${TEMP_OFF:-85}" ]; then hot=$((hot+1)); else hot=0; fi
  if [ $hot -ge 3 ]; then notify "Uebertemperatur ${t} C, fahre herunter" ""; sleep 5; nas_poweroff
  elif [ "$t" -ge "${TEMP_WARN:-70}" ]; then led nsa325:red:hdd1 timer; [ -n "$warned" ] || notify "Temperatur ${t} C" "Warnschwelle ${TEMP_WARN} C"; warned=1
  elif [ -n "$warned" ]; then apply_leds; warned=; fi; sleep 30; done; }

# --- Copy-Taste: USB-Datentraeger nach /mnt/data/usbcopy/DATUM kopieren ---
usb_copy() {
  [ -f /tmp/usbcopy.run ] && return; : > /tmp/usbcopy.run; led nsa325:green:copy timer
  src=; for p in /sys/block/sd?; do readlink -f $p | grep -q /usb && for q in $p/sd??*; do [ -e "$q" ] && src=${q##*/} && break 2; done; done
  dst=/mnt/data/usbcopy/$(date +%Y%m%d-%H%M)
  if [ -n "$src" ] && grep -q " /mnt/data .*rw," /proc/mounts && grep -q "^/dev/$src " /proc/mounts && mkdir -p $dst && cp -a /mnt/$src/. $dst/; then
    klog "usbcopy: $src -> $dst"; led nsa325:green:copy default-on
  else klog "usbcopy: fehlgeschlagen (USB-Platte eingehaengt? Datenplatte rw?)"; led nsa325:red:copy default-on; fi
  rm -f /tmp/usbcopy.run; sleep 10; led nsa325:green:copy none; led nsa325:red:copy none; }

# --- SMART (smartctl aus Entware), taeglich ---
smart_check() { command -v smartctl >/dev/null || return 0; r=
  for d in /dev/sd?; do s=$(smartctl -H $d 2>/dev/null | sed -n 's/.*result: *//p'); r="$r${d##*/}:${s:-?} "
    case "$s" in PASSED|"") ;; *) notify "SMART-Fehler $d" "$(smartctl -H -A $d 2>&1 | tail -30)";; esac; done; echo "$r" > /tmp/smart.status; }

# --- USV (upsc aus Entware nut): bei Akkubetrieb unter UPS_MIN % herunterfahren ---
ups_check() { command -v upsc >/dev/null && [ -n "$UPS" ] || return 0
  st=$(upsc "$UPS" ups.status 2>/dev/null); ch=$(upsc "$UPS" battery.charge 2>/dev/null); echo "$st $ch%" > /tmp/ups.status
  case "$st" in *OB*) [ "${ch:-100}" -le "${UPS_MIN:-30}" ] && { notify "USV-Akku ${ch}%, fahre herunter" ""; poweroff; };; esac; }

# --- Strom: Wake-on-LAN und Stromausfall ueber den Controller, Einschalt-Zeit ueber den RTC-Wecker ---
# PCF8563 (I2C 0x51, vom RTC-Treiber belegt, daher -f): Alarm-Ausgang weckt das NAS ueber den Controller
bcd() { printf "0x%d%d" $(($1/10)) $(($1%10)); }
rtc_alarm() { # HH:MM Ortszeit, leer = aus; die RTC laeuft in UTC
  if [ -z "$1" ]; then i2cset -f -y 0 0x51 0x09 0x80; i2cset -f -y 0 0x51 0x0a 0x80; i2cset -f -y 0 0x51 0x01 0x00; return; fi
  s=$(date -d "$1" +%s 2>/dev/null) || return 1; set -- $(date -u -d "@$s" "+%H %M")
  i2cset -f -y 0 0x51 0x09 $(bcd ${2#0}) && i2cset -f -y 0 0x51 0x0a $(bcd ${1#0}) &&
  i2cset -f -y 0 0x51 0x0b 0x80 && i2cset -f -y 0 0x51 0x0c 0x80 && i2cset -f -y 0 0x51 0x01 0x02; }  # Tag egal, AIE an, AF aus
apply_power() { case "${PWR_RESTORE:-former}" in off) mcu_cmd 7 0;; *) mcu_cmd 7 1;; esac
  mcu_cmd 6 $([ "$WOL" = 1 ] && echo 1 || echo 0); rtc_alarm "$SCHED_ON"; }
# Summer an MPP44 (pwm-gpio im Device Tree, ~1 kHz)
beep_nas() { # dauer_ms [anzahl]
  P=/sys/class/pwm/pwmchip0; [ -d $P ] || return 1; [ -d $P/pwm0 ] || echo 0 > $P/export
  echo 1000000 > $P/pwm0/period; echo 500000 > $P/pwm0/duty_cycle; n=${2:-1}
  while [ $n -gt 0 ]; do echo 1 > $P/pwm0/enable; usleep $(( ${1:-200} * 1000 )); echo 0 > $P/pwm0/enable; usleep 150000; n=$((n-1)); done; }
# Platte 2 (zweiter SATA-Port, GPIO 47) stromlos schalten: erst aushaengen und abmelden, dann Strom aus
hdd2_dev() { for b in /sys/block/sd?; do case "$(readlink -f $b)" in */ata2/*) echo ${b##*/}; return;; esac; done; }
hdd2_power() { L=/sys/class/leds/nsa325:power:hdd2; [ -e $L ] || return 1
  if [ "$1" = off ]; then d=$(hdd2_dev)
    if [ -n "$d" ]; then for m in $(awk -v d=/dev/$d "index(\$1,d)==1{print \$2}" /proc/mounts | sort -r); do umount "$m" || return 1; done
      sync; echo 1 > /sys/block/$d/device/delete; sleep 2; fi
    echo 0 > $L/brightness; klog "Platte 2: Strom aus"
  else echo 1 > $L/brightness; sleep 10; for h in /sys/class/scsi_host/host*/scan; do echo "- - -" > $h; done; sleep 5; mount_all; klog "Platte 2: Strom an"; fi; }
# Jumbo Frames: MTU setzen, bei Verbindungsverlust zum Router sofort zurueck auf 1500
apply_mtu() { m=${MTU:-1500}; ip link set eth0 mtu $m || return 1; [ "$m" = 1500 ] && return
  gw=$(ip route | awk "/^default/{print \$3; exit}"); sleep 3
  [ -z "$gw" ] || ping -c 3 -W 2 "$gw" >/dev/null 2>&1 || { ip link set eth0 mtu 1500; cfg_set MTU 1500; klog "MTU $m: Router nicht erreichbar, zurueck auf 1500"; }; }

# --- Zeitplan: SCHEDULE="Mo-Fr 01:00 off; ..." -> crond; Einschalten braucht RTC-Wecker (rtcwake), sonst nur Aus ---
apply_schedule() { mkdir -p /var/spool/cron/crontabs; : > /var/spool/cron/crontabs/root
  [ -n "$SCHED_OFF" ] && echo "${SCHED_OFF#*:} ${SCHED_OFF%%:*} * * ${SCHED_DAYS:-*} . /lib/nsa325.sh; cfg_load; notify "Zeitplan: ausschalten" ""; nas_poweroff" >> /var/spool/cron/crontabs/root
  [ -n "$MIRROR_TIME" ] && [ -n "$PEER_HOST" ] && echo "${MIRROR_TIME#*:} ${MIRROR_TIME%%:*} * * * . /lib/nsa325.sh; cfg_load; mirror_push" >> /var/spool/cron/crontabs/root
  echo "0 4 * * * . /lib/nsa325.sh; cfg_load; smart_check" >> /var/spool/cron/crontabs/root
  echo "* * * * * . /lib/nsa325.sh; cfg_load; ups_check" >> /var/spool/cron/crontabs/root
  killall crond 2>/dev/null; crond -c /var/spool/cron/crontabs; }
# --- Verbund: zwei Geraete mit gemeinsamem Schluessel (CLUSTER_KEY), Steuerung ueber die API ---
h256() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
peer_call() { # aktion [weitere=post&daten]
  [ -n "$PEER_HOST" ] && [ -n "$CLUSTER_KEY" ] || return 1; t=$(date +%s)
  wget -q -T 8 -O - --post-data "t=$t&h=$(h256 "$CLUSTER_KEY:$t:$1")${2:+&$2}" "http://$PEER_HOST:${PEER_PORT:-80}/cgi-bin/api?a=$1" 2>/dev/null; }

# Download-Verbund: abwechselnd lokal und auf dem Partnergeraet laden (doppelter Gesamtdurchsatz)
DL=/mnt/data/downloads
dl_start() { # url [dateiname]
  grep -q " /mnt/data .*rw," /proc/mounts || return 1; mkdir -p $DL/.q
  id=$(date +%s)$$; n=$(basename "${2:-${1%%\?*}}" | tr -cd "A-Za-z0-9._ ()+-"); [ -n "$n" ] || n=download.$id
  printf '%s\n%s\n' "$1" "$n" > $DL/.q/$id
  ( cd $DL && if wget -c -q -T 30 -O "$n" "$1" 2>/dev/null; then echo ok; else echo fehler; fi > $DL/.q/$id.st ) >/dev/null 2>&1 & }
dl_list() { for q in $DL/.q/[0-9]*; do [ -f "$q" ] || continue; case $q in *.st) continue;; esac
  { read u; read n; } < $q; st=$(cat $q.st 2>/dev/null || echo laeuft); sz=$(ls -l "$DL/$n" 2>/dev/null | awk '{print $5}')
  printf '{"id":"%s","name":"%s","url":"%s","state":"%s","size":"%s"},' "${q##*/}" "$(js "$n")" "$(js "$u")" "$st" "${sz:-0}"; done; }

# Spiegel: Ordner der Datenplatte zum Partner streamen (tar | nc), Ziel dort /mnt/data/mirror/<host>
# shortcut: Vollkopie ohne Verschluesselung im LAN; mit dbclient/rsync im naechsten Build inkrementell und per SSH
mirror_push() {
  r=$(peer_call mirror_recv "from=$(hostname)") || { klog "spiegel: Partner nicht erreichbar"; return 1; }
  case "$r" in *'"ok":true'*) ;; *) klog "spiegel: Partner lehnt ab: $r"; return 1;; esac
  sleep 1; tar cf - -C /mnt/data --exclude=./mirror --exclude=./opt ${MIRROR_DIRS:-.} 2>/dev/null | nc "$PEER_HOST" 7325
  klog "spiegel: zu $PEER_HOST uebertragen"; date '+%F %T' > /tmp/mirror.last; }
mirror_recv() { # vom Partner ausgeloest
  grep -q " /mnt/data .*rw," /proc/mounts || return 1; d=/mnt/data/mirror/$1; mkdir -p "$d"
  ( timeout 3600 nc -l -p 7325 | tar xf - -C "$d"; klog "spiegel: von $1 empfangen" ) >/dev/null 2>&1 & }

# Neuer Download: bei Verbund jeden zweiten an den Partner geben (lokal, wenn er nicht antwortet)
dl_route() { # url [dateiname] -> gibt "partner" oder "lokal" aus
  n=$(ls $DL/.q 2>/dev/null | grep -vc st)
  if [ "${DL_SPLIT:-1}" = 1 ] && [ -n "$PEER_HOST" ] && [ $((n % 2)) = 1 ]; then
    e=$(printf '%s' "$1" | sed 's/%/%25/g; s/&/%26/g; s/+/%2B/g; s/ /%20/g'); case "$(peer_call peer_dl "url=$e")" in *'"ok":true'*) echo partner; return 0;; esac; fi
  dl_start "$1" "$2" && echo lokal; }
# --- Windows-Freigabe: Samba aus Entware, Freigabe "data" = /mnt/data, Benutzer admin mit dem Web-Passwort ---
smb_users() { # Entware-glibc liest Konten aus /opt/etc
  grep -q '^admin:' /opt/etc/passwd || echo 'admin:x:1000:1000:admin:/mnt/data:/opt/bin/false' >> /opt/etc/passwd
  grep -q '^admin:' /opt/etc/group || echo 'admin:x:1000:' >> /opt/etc/group; touch /opt/etc/samba/smbpasswd; chmod 600 /opt/etc/samba/smbpasswd; }
smb_apply() { s=/opt/etc/init.d/S91smb; [ -x /opt/sbin/smbd ] || return 0
  if [ "$SMB" != 1 ]; then killall smbd nmbd wsdd2 2>/dev/null; chmod -x $s /opt/etc/init.d/S*wsdd2 2>/dev/null; return 0; fi
  grep -q " /mnt/data " /proc/mounts || { klog "smb: /mnt/data nicht eingehaengt, Freigabe nicht gestartet"; return 0; }
  smb_users; chmod +x $s /opt/etc/init.d/S*wsdd2 2>/dev/null; mkdir -p /opt/var/lib/samba/private /opt/var/run/samba/ncalrpc /opt/var/cache/samba /opt/var/log/samba
  cat > /opt/etc/samba/smb.conf <<C
[global]
 netbios name = $(echo "$HOSTNAME" | cut -c1-15)
 server string = Zy-DE-OS
 workgroup = WORKGROUP
 interfaces = lo eth0
 security = user
 map to guest = never
 passdb backend = smbpasswd
 smb passwd file = /opt/etc/samba/smbpasswd
 server min protocol = SMB2
 load printers = no
 disable spoolss = yes
 log level = 0
 dos charset = ASCII
[data]
 path = /mnt/data
 valid users = admin
 force user = root
 read only = no
C
  printf '%s\n%s\n' "$WEB_PASS" "$WEB_PASS" | smbpasswd -a -s admin >/dev/null 2>&1
  if pidof smbd >/dev/null; then killall -HUP smbd; else smbd -D; nmbd -D; fi
  command -v wsdd2 >/dev/null && ! pidof wsdd2 >/dev/null && wsdd2 -d -N "$(echo "$HOSTNAME" | cut -c1-15)" 2>/dev/null; }
