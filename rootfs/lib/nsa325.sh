# Gemeinsame Funktionen fuer init und Weboberflaeche (busybox sh)
CFG=/cfg/nsa325.conf
klog() { echo "nsa325: $*" > /dev/kmsg 2>/dev/null; }
# DATA_UUID legt die Datenplatte fest; welchen Namen (sda1 ...) sie gerade hat, ermittelt mount_all
cfg_load() { . /etc/nsa325.defaults; [ -f $CFG ] && . $CFG; [ -n "$DATA_UUID" ] && [ -f /tmp/data.dev ] && DATA_DEV=$(cat /tmp/data.dev); return 0; }
# Wert pruefen: nur harmlose Zeichen, damit die Datei sicher per "." geladen werden kann
cfg_ok() { case "$1" in *[!A-Za-z0-9._:/@,+=?\&%~*\ -]*) return 1;; esac; }
rx_ok() { cfg_ok "$1" && echo "$1" | grep -qE "^($2)$"; }
cfg_valid() { case "$1" in
  WEB_PASS) [ ${#2} -ge 6 ] && cfg_valid _PASS "$2";;
  *_PASS) case "$2" in *"'"*) return 1;; esac; [ "$(printf '%s' "$2" | tr -cd '\040-\176')" = "$2" ];;  # druckbares ASCII ohne '
  SCHED_ON|SCHED_OFF|MIRROR_TIME|BACKUP_TIME) rx_ok "$2" '|([01][0-9]|2[0-3]):[0-5][0-9]';;
  SCHED_DAYS) rx_ok "$2" '[0-9*,/-]*';; HOSTNAME) rx_ok "$2" '[A-Za-z0-9][A-Za-z0-9-]{0,62}';;
  WEB_PORT|WG_PORT) rx_ok "$2" '[1-9][0-9]{0,4}' && [ "$2" -le 65535 ];; DATA_DEV) rx_ok "$2" '|sd[a-z][0-9]{0,2}';;
  BACKUP_DEV|DATA_UUID) rx_ok "$2" '[A-Za-z0-9-]*';;
  SHARES) rx_ok "$2" '|[A-Za-z0-9-]+:[A-Za-z0-9_-]{1,32}( [A-Za-z0-9-]+:[A-Za-z0-9_-]{1,32})*';;
  *) cfg_ok "$2";; esac; }
cfg_set() { # key value
  case "$1" in *[!A-Z0-9_]*|"") return 1;; esac
  cfg_valid "$1" "$2" || return 1
  mkdir -p /cfg; touch $CFG
  grep -v "^$1=" $CFG > $CFG.new; printf "%s='%s'\n" "$1" "$2" >> $CFG.new; mv $CFG.new $CFG; sync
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
  rm -rf /tmp/cfg.bak; cp -a /cfg /tmp/cfg.bak  # vor dem Aushaengen, /cfg liegt evtl. nur im RAM
  umount /cfg 2>/dev/null; grep -q " /cfg " /proc/mounts && return 1
  ubidetach -m "$n" /dev/ubi_ctrl 2>/dev/null
  flash_eraseall -q /dev/mtd$n || return 1
  ubiattach -m "$n" -d 0 /dev/ubi_ctrl || return 1
  ubimkvol /dev/ubi0 -N cfg -m || return 1
  mount -t ubifs ubi0:cfg /cfg || return 1
  cp -a /tmp/cfg.bak/. /cfg/; rm -rf /tmp/cfg.bak; sync
}
# Paketspeicher /opt: UBIFS auf rootfs1 (48 MB, frueher Original-Firmware), unabhaengig von der Datenplatte
opt_mount() { n=$(mtdnum rootfs1); [ -n "$n" ] || return 1
  [ -e /dev/ubi1 ] || ubiattach -m "$n" -d 1 /dev/ubi_ctrl >/dev/null 2>&1 || return 1
  [ -e /dev/ubi1_0 ] && mount -t ubifs ubi1:opt /opt 2>/dev/null; }
opt_format() { n=$(mtdnum rootfs1); [ -n "$n" ] || return 1
  # rootfs1 gehoert zur Original-Firmware, solange Slot 1 sie noch startet
  dd if=/dev/mtd$(mtdnum kernel_1) bs=64 count=1 2>/dev/null | grep -q Zy-DE-OS || return 2
  umount /opt 2>/dev/null; grep -q " /opt " /proc/mounts && return 1; ubidetach -d 1 /dev/ubi_ctrl 2>/dev/null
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
    udhcpc -b -i eth0 -x hostname:"$HOSTNAME" -s /etc/udhcpc.sh >/dev/null 2>&1 &
  fi
}
apply_time() { export TZ; echo "$TZ" > /etc/TZ; hwclock -s -u 2>/dev/null; ( sleep 20; ntp_sync ) & }
ntp_sync() { timeout 60 ntpd -q -n -p "$NTP" >/dev/null 2>&1 && hwclock -w -u; }

# --- Platten ---
# MOUNTS="<uuid>:rw sdb3:ro"; nicht gelistete Partitionen werden nur lesend eingehaengt.
# UUID zuerst, weil sda/sdb/sdc mit USB-Platten bei jedem Start anders verteilt sein koennen; Geraetenamen nur aus alten Einstellungen
mount_mode() { local e k; for k in "$(blk $1 UUID)" $1; do [ -n "$k" ] && for e in $MOUNTS; do [ "${e%%:*}" = "$k" ] && { echo "${e#*:}"; return; }; done; done; echo ro; }
# Partitionen einer Platte; ohne Partitionstabelle zaehlt die ganze Platte als eine
parts_of() { set -- "$1" /sys/block/$1/$1[0-9]*; [ -e "$2" ] || { echo $1; return; }; shift; for p; do echo ${p##*/}; done; }
# Dateisystem, gemerkt je Geraet: sonst weckt jede Statusabfrage schlafende Platten
blk() { c=/tmp/fs.$1.$(cat /sys/block/${1%%[0-9]*}/diskseq 2>/dev/null); [ -s $c ] || blkid /dev/$1 > $c 2>/dev/null; sed -n "s/.* $2=\"\([^\"]*\)\".*/\1/p" $c; }
fstype() { blk $1 TYPE; }
by_uuid() { [ -n "$1" ] && for b in /sys/block/sd?; do [ -e "$b" ] && for p in $(parts_of ${b##*/}); do [ "$(blk $p UUID)" = "$1" ] && { echo $p; return; }; done; done; return 1; }
# ext-Dateisystem pruefen; was sich nicht reparieren laesst, steht in /tmp/fsck.<partition>
fs_check() { # partition [-fy]
  local o rc; o=$(e2fsck ${2:--p} /dev/$1 2>&1); rc=$?
  if [ $rc -lt 4 ]; then rm -f /tmp/fsck.$1; [ $rc = 0 ] || klog "$1: Dateisystem repariert"; return 0; fi
  printf '%s\n' "$o" | tail -20 > /tmp/fsck.$1; klog "$1: Dateisystem beschaedigt, Reparatur fehlgeschlagen"; return 1; }
fs_repair() { echo $1 > /tmp/fsck.run; ( flock 9; fs_check $1 -fy && klog "$1: Pruefung abgeschlossen, Dateisystem in Ordnung" ) 9>/tmp/mount.lock; rm -f /tmp/fsck.run; mount_all; smb_apply; }
mounted() { awk -v d=/dev/$1 '$1==d{print $2}' /proc/mounts | sed '1!G;h;$!d'; }  # letzter Einhaengepunkt zuerst
mount_set() { local e n u; n=; u=$(blk $1 UUID); for e in $MOUNTS; do case "${e%%:*}" in "$1"|"$u") ;; *) n="$n $e";; esac; done; n="$n ${u:-$1}:$2"; cfg_set MOUNTS "${n# }"; cfg_load; }
data_set() { cfg_set DATA_DEV "$1" || return 1; cfg_set DATA_UUID "$([ -n "$1" ] && blk $1 UUID)"; echo "$1" > /tmp/data.dev; cfg_load; }
# SHARES="<uuid>:<name> ...": weitere Platten als eigene Netzwerkfreigabe. Jede liegt fest unter /mnt/freigabe/<name>,
# so landet eine offene Verbindung nach dem Umstecken nie auf einer anderen Platte
share_of() { local e u; u=$(blk $1 UUID); [ -n "$u" ] && for e in $SHARES; do [ "${e%%:*}" = "$u" ] && { echo "${e#*:}"; return; }; done; }
share_mount() { local e n p t
  for t in /mnt/freigabe/*; do [ -d "$t" ] || continue; n=${t##*/}; p=; for e in $SHARES; do [ "${e#*:}" = "$n" ] && p=$(by_uuid ${e%%:*}); done
    [ -n "$p" ] && grep -q "^/dev/$p $t " /proc/mounts || { umount -l $t; rmdir $t; } 2>/dev/null; done
  for e in $SHARES; do n=${e#*:}; t=/mnt/freigabe/$n; p=$(by_uuid ${e%%:*}) && grep -q "^/dev/$p /mnt/$p " /proc/mounts || continue
    grep -q " $t " /proc/mounts || { mkdir -p $t; mount --bind /mnt/$p $t || rmdir $t; }; done; }
mount_all() { ( flock 9
  [ -n "$DATA_UUID" ] && { DATA_DEV=$(by_uuid $DATA_UUID); echo "$DATA_DEV" > /tmp/data.dev; }
  for b in /sys/block/sd?; do [ -e "$b" ] || continue; for d in $(parts_of ${b##*/}); do
    grep -q " /mnt/$d " /proc/mounts && continue
    t=$(fstype $d); o=noatime
    case "$t" in ext2|ext3|ext4|exfat|xfs|btrfs) ;; vfat) o=$o,utf8;; ntfs) t=ntfs3; o=$o,iocharset=utf8;; *) continue;; esac
    m=$(mount_mode $d); [ "$m" = off ] && continue
    case "$m:$t" in rw:ext?) fs_check $d || { m=ro; ( sleep 30; notify "Dateisystem auf $d beschaedigt, nur lesend eingehaengt" "$(cat /tmp/fsck.$d)" ) 9>&- & };; esac
    mkdir -p /mnt/$d; if mount -t "$t" -o "$m",$o /dev/$d /mnt/$d 2>/dev/null; then klog "$d ($t) $m eingehaengt"
    # NTFS nach unsauberem Abziehen: Schreiben wird verweigert, Lesen geht
    elif [ $m = rw ] && mount -t "$t" -o ro,$o /dev/$d /mnt/$d 2>/dev/null; then klog "$d ($t) laesst sich nicht beschreibbar einhaengen, nur lesend"
    else klog "$d ($t) laesst sich nicht einhaengen"; fi
  done; done
  [ -n "$DATA_DEV" ] && grep -q " /mnt/$DATA_DEV " /proc/mounts && ! grep -q " /mnt/data " /proc/mounts && { mkdir -p /mnt/data; mount --bind /mnt/$DATA_DEV /mnt/data; }
  if [ "$OPT_STORE" != nand ] && [ "$OPT_ON_DATA" = 1 ] && grep -q " /mnt/data .*rw," /proc/mounts; then mkdir -p /mnt/data/opt; mount --bind /mnt/data/opt /opt; fi
  # Einstellungen aus aelteren Builds: interne Datenplatte einmalig auf ihre UUID festlegen
  [ -z "$DATA_UUID" ] && [ -n "$DATA_DEV" ] && grep -q "^/dev/$DATA_DEV /mnt/data " /proc/mounts && ! on_usb $DATA_DEV && [ -n "$(blk $DATA_DEV UUID)" ] && { mount_set $DATA_DEV $(mount_mode $DATA_DEV); data_set $DATA_DEV; }
  p=$(by_uuid "$BACKUP_DEV") && ln -sfn /mnt/$p/Zy-Backup /mnt/backup  # Freigabe "backup"
  share_mount
) 9>/tmp/mount.lock; cfg_load; }
on_usb() { readlink -f /sys/block/${1%%[0-9]*} | grep -q /usb; }
# USB-Datentraeger im Betrieb: neue einhaengen, abgezogene aufraeumen
# old ist anfangs leer: der erste Durchlauf holt Platten nach, die waehrend des Starts erst spaeter bereit waren
hotplug_loop() { old=; while sleep 5; do new=$(cat /proc/partitions); [ "$new" = "$old" ] && continue; old=$new; sleep 2; cfg_load
  for x in $(awk '$1~/^\/dev\/sd/{print $1}' /proc/mounts | sort -u); do [ -b $x ] || { for y in $(mounted ${x##*/}); do umount -l $y; case $y in /mnt/*) rmdir $y 2>/dev/null;; esac; done; klog "${x##*/} entfernt"; }; done
  mount_all; apply_spindown; smb_apply; done; }

# --- Dienste ---
start_base_services() {
  if [ "$SSH" = 1 ] && [ -x /bin/dropbearmulti ]; then
    mkdir -p /cfg/dropbear /root/.ssh 2>/dev/null || mkdir -p /tmp/dropbear
    K=/cfg/dropbear; cfg_persistent || K=/tmp/dropbear
    mkdir -p $K
    [ -f $K/host_ed25519 ] || dropbearkey -t ed25519 -f $K/host_ed25519 >/dev/null 2>&1
    cat /cfg/authorized_keys /cfg/peer_key /etc/dropbear/authorized_keys > /root/.ssh/authorized_keys 2>/dev/null
    pidof dropbear >/dev/null || dropbear -r $K/host_ed25519 -p 22
  else killall dropbear 2>/dev/null; fi
  if [ "$TELNET" != 1 ] || [ -z "$WEB_PASS" ]; then killall telnetd 2>/dev/null
  else printf 'root:%s\n' "$WEB_PASS" | chpasswd -c sha256 >/dev/null 2>&1; pidof telnetd >/dev/null || telnetd -l /bin/login; fi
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

# --- Benachrichtigung: E-Mail ueber BusyBox sendmail, Port 465 mit TLS (STARTTLS kann BusyBox nicht) ---
notify() { # betreff text
  klog "alarm: $1"; [ "$BEEP" = 1 ] && beep_nas 200 3 &
  [ -n "$MAIL_TO" ] && [ -n "$MAIL_SMTP" ] || return 0
  msg=$(printf 'Subject: [%s] %s\nFrom: %s\nTo: %s\n\n%s\n' "$(hostname)" "$1" "${MAIL_FROM:-$MAIL_USER}" "$MAIL_TO" "$2")
  case "$MAIL_SMTP" in *:465) set -- -H "ssl_client $MAIL_SMTP";; *) set -- -S "$MAIL_SMTP";; esac
  printf '%s\n' "$msg" | timeout 40 sendmail "$@" ${MAIL_USER:+-au"$MAIL_USER"} ${MAIL_PASS:+-ap"$MAIL_PASS"} -f "${MAIL_FROM:-$MAIL_USER}" "$MAIL_TO" 2>/dev/null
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
  mount_all; src=; for p in /sys/block/sd?; do on_usb ${p##*/} && for q in $(parts_of ${p##*/}); do [ -z "$(share_of $q)" ] && grep -q "^/dev/$q " /proc/mounts && src=$q && break 2; done; done
  dst=/mnt/data/usbcopy/$(date +%Y%m%d-%H%M)
  if [ -n "$src" ] && grep -q " /mnt/data .*rw," /proc/mounts && grep -q "^/dev/$src " /proc/mounts && mkdir -p $dst && cp -a /mnt/$src/. $dst/ && sync; then
    klog "usbcopy: $src -> $dst"; led nsa325:green:copy default-on
  else klog "usbcopy: fehlgeschlagen (USB-Platte eingehaengt? Datenplatte rw?)"; led nsa325:red:copy default-on; fi
  rm -f /tmp/usbcopy.run; sleep 10; led nsa325:green:copy none; led nsa325:red:copy none; }

# --- Platten ueberwachen (stuendlich): Fuellstand, und SMART (smartctl aus Entware) taeglich, sobald die Platte ohnehin laeuft ---
disk_check() { for m in $(awk '$2~/^\/mnt\/sd/ && $4~/^rw/{print $2}' /proc/mounts); do d=${m##*/}; p=$(df -k $m | awk 'NR==2{print $5+0}')
    if [ "${p:-0}" -ge 90 ]; then [ -f /tmp/full.$d ] || { : > /tmp/full.$d; notify "$d ist zu $p % voll" "$(df -h $m)"; }
    elif [ "${p:-0}" -lt 85 ]; then rm -f /tmp/full.$d; fi; done; smart_check; }
smart_check() { command -v smartctl >/dev/null || return 0; mkdir -p /cfg/smart
  for d in /dev/sd?; do n=${d##*/}; [ "$(cat /tmp/smart.day.$n 2>/dev/null)" = "$(date +%F)" ] && continue
    o=$(smartctl -n standby -i -H -A $d 2>/dev/null); case "$o" in *"in STANDBY"*|*"in SLEEP"*) continue;; esac; date +%F > /tmp/smart.day.$n
    s=$(printf '%s\n' "$o" | sed -n 's/.*result: *//p'); id=$(printf '%s\n' "$o" | sed -n 's/^Serial Number: *//p' | tr -cd 'A-Za-z0-9_-')
    # 5 = ersetzte, 197 = wartende, 198 = unlesbare Sektoren; gemeldet wird nur ein Anstieg
    b=$(printf '%s\n' "$o" | awk '$1==5||$1==197||$1==198{x+=$10}END{print x+0}'); echo "$n: ${s:-keine Angabe}, defekte Sektoren: $b" > /tmp/smart.$n
    case "$s" in PASSED|"") ;; *) notify "SMART-Fehler $n" "$o";; esac
    [ -n "$id" ] || continue; l=$(cat /cfg/smart/$id 2>/dev/null); [ "$b" = "${l:-0}" ] && continue
    echo $b > /cfg/smart/$id; [ "$b" -gt "${l:-0}" ] && notify "$n: $b defekte Sektoren (vorher ${l:-0})" "$o"; done; }

# --- Sicherung der Datenplatte auf eine zweite Platte: "aktuell" ist der letzte Stand, "alt" sammelt geaenderte und geloeschte Dateien ---
backup_run() { ( flock -n 8 || exit 0; : > /tmp/backup.run; e=; p=$(by_uuid "$BACKUP_DEV"); m=/mnt/$p; d=$m/Zy-Backup/$(hostname)
  mo=$(awk -v m=$m '$2==m{split($4,o,",");print o[1]}' /proc/mounts)
  cs=; [ "$(fstype $p)" = ntfs ] && cs=,iocharset=utf8  # ntfs3 verlangt beim Umhaengen denselben Zeichensatz
  if [ -z "$p" ] || [ -z "$mo" ]; then e="Sicherungsplatte fehlt oder ist nicht eingehaengt"
  elif [ ${p%%[0-9]*} = ${DATA_DEV%%[0-9]*} ]; then e="Ziel liegt auf der Datenplatte selbst"
  elif ! grep -q "^/dev/$DATA_DEV /mnt/data " /proc/mounts; then e="Datenplatte nicht eingehaengt"
  elif [ -f /tmp/fsck.$p ]; then e="Dateisystem der Sicherungsplatte ist beschaedigt"
  # sonst nur lesend eingehaengt: nur fuer die Dauer der Sicherung beschreibbar
  elif [ $mo = ro ] && ! mount -o remount,rw$cs $m 2>/dev/null; then e="Sicherungsplatte ist nicht beschreibbar"
  else case "$(fstype $p)" in vfat|exfat|ntfs) o="-rt --modify-window=2";; *) o=-a;; esac
    r=$(mkdir -p "$d/aktuell" "$d/alt" && nice -n 10 rsync $o --delete --backup --backup-dir="$d/alt/$(date +%Y%m%d-%H%M)" --exclude=/opt --exclude=/lost+found /mnt/data/ "$d/aktuell/" 2>&1); rc=$?
    case $rc in 0|24) ls "$d/alt" | head -n -30 | while read x; do rm -rf "$d/alt/$x"; done;; *) e="unvollstaendig ($rc): $(printf '%s' "$r" | tail -3)";; esac  # 24 = Datei waehrenddessen verschwunden
    sync; [ $mo = ro ] && mount -o remount,ro$cs $m; fi
  if [ -n "$e" ]; then echo "Fehler $(date '+%d.%m. %H:%M'): $e" > /cfg/backup.last; notify "Sicherung fehlgeschlagen" "$e"; else echo "OK $(date '+%d.%m.%Y %H:%M')" > /cfg/backup.last; klog "sicherung: fertig auf $p"; fi
  rm -f /tmp/backup.run ) 8>/tmp/backup.lock; }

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
    if [ -n "$d" ]; then for m in $(awk -v d=/dev/$d 'index($1,d)==1{print $2}' /proc/mounts | sed '1!G;h;$!d'); do umount "$m" || return 1; done
      sync; echo 1 > /sys/block/$d/device/delete; sleep 2; fi
    echo 0 > $L/brightness; klog "Platte 2: Strom aus"
  else echo 1 > $L/brightness; sleep 10; for h in /sys/class/scsi_host/host*/scan; do echo "- - -" > $h; done; sleep 5; mount_all; klog "Platte 2: Strom an"; fi; }
# Jumbo Frames: MTU setzen, bei Verbindungsverlust zum Router sofort zurueck auf 1500
apply_mtu() { m=${MTU:-1500}; ip link set eth0 mtu $m || return 1; [ "$m" = 1500 ] && return
  i=0; while [ $i -lt 15 ]; do sleep 2; gw=$(ip route | awk "/^default/{print \$3; exit}"); [ -n "$gw" ] && break; i=$((i+1)); done
  [ -z "$gw" ] || ping -c 3 -W 2 "$gw" >/dev/null 2>&1 || { ip link set eth0 mtu 1500; cfg_set MTU 1500; klog "MTU $m: Router nicht erreichbar, zurueck auf 1500"; }; }

# --- Zeitplan: SCHEDULE="Mo-Fr 01:00 off; ..." -> crond; Einschalten braucht RTC-Wecker (rtcwake), sonst nur Aus ---
apply_schedule() { mkdir -p /var/spool/cron/crontabs; : > /var/spool/cron/crontabs/root
  [ -n "$SCHED_OFF" ] && echo "${SCHED_OFF#*:} ${SCHED_OFF%%:*} * * ${SCHED_DAYS:-*} . /lib/nsa325.sh; cfg_load; notify 'Zeitplan: ausschalten' ''; nas_poweroff" >> /var/spool/cron/crontabs/root
  [ -n "$MIRROR_TIME" ] && [ -n "$PEER_HOST" ] && echo "${MIRROR_TIME#*:} ${MIRROR_TIME%%:*} * * * . /lib/nsa325.sh; cfg_load; mirror_push" >> /var/spool/cron/crontabs/root
  [ -n "$BACKUP_TIME" ] && [ -n "$BACKUP_DEV" ] && echo "${BACKUP_TIME#*:} ${BACKUP_TIME%%:*} * * * . /lib/nsa325.sh; cfg_load; backup_run" >> /var/spool/cron/crontabs/root
  echo "7 * * * * . /lib/nsa325.sh; cfg_load; disk_check" >> /var/spool/cron/crontabs/root
  echo "30 4 * * * . /lib/nsa325.sh; cfg_load; ntp_sync" >> /var/spool/cron/crontabs/root
  [ "$ADBLOCK" = 1 ] && echo "45 4 * * 1 . /lib/nsa325.sh; cfg_load; ad_update" >> /var/spool/cron/crontabs/root
  echo "* * * * * . /lib/nsa325.sh; cfg_load; ups_check" >> /var/spool/cron/crontabs/root
  killall crond 2>/dev/null; crond -c /var/spool/cron/crontabs; }
# --- Verbund: zwei Geraete mit gemeinsamem Schluessel (CLUSTER_KEY), Steuerung ueber die API ---
h256() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
sig() { h256 "$CLUSTER_KEY:$(h256 "$CLUSTER_KEY:$1")"; }
peer_drop() { rm -f /cfg/peer_key; start_base_services; }  # Partner darf nicht mehr spiegeln
peer_call() { # aktion [weitere=post&daten]
  [ -n "$PEER_HOST" ] && [ -n "$CLUSTER_KEY" ] || return 1; t=$(date +%s)
  wget -q -T 8 -O - --post-data "t=$t&h=$(sig "$t:$1:$2")&$2" "http://$PEER_HOST:${PEER_PORT:-80}/cgi-bin/api?a=$1" 2>/dev/null; }

# Download-Verbund: abwechselnd lokal und auf dem Partnergeraet laden (doppelter Gesamtdurchsatz)
DL=/mnt/data/downloads
dl_start() { # url [dateiname]
  grep -q " /mnt/data .*rw," /proc/mounts || return 1; mkdir -p $DL/.q
  id=$(date +%s)$$; url=$1; n=$(basename "${2:-${1%%\?*}}" | tr -cd "A-Za-z0-9._ ()+-"); [ -n "$n" ] || n=download.$id
  # gleicher Name, andere Adresse: umbenennen, sonst haengt wget -c an eine fremde Datei an
  same=; used=; [ -e "$DL/$n" ] && used=1
  for q in $(dl_ids); do { read u; read x; } < $DL/.q/$q; [ "$x" = "$n" ] || continue; used=1
    [ "$u" = "$url" ] && { same=1; [ -f $DL/.q/$q.st ] || return 0; }; done
  [ -n "$used" ] && [ -z "$same" ] && n=$id-$n
  printf '%s\n%s\n' "$url" "$n" > $DL/.q/$id; dl_run $id; }
dl_ids() { ls $DL/.q 2>/dev/null | grep -E '^[0-9]+$'; }
dl_run() { { read u; read n; } < $DL/.q/$1
  ( cd $DL && if wget -c -q -T 30 -O "$n" "$u" 2>/dev/null; then echo ok; else echo fehler; fi > $DL/.q/$1.st ) >/dev/null 2>&1 & }
dl_resume() { for q in $(dl_ids); do [ -f $DL/.q/$q.st ] || dl_run $q; done; }  # nach einem Neustart
dl_clear() { for q in $(dl_ids); do [ -f $DL/.q/$q.st ] && rm -f $DL/.q/$q $DL/.q/$q.st; done; }
dl_list() { for q in $DL/.q/[0-9]*; do [ -f "$q" ] || continue; case $q in *.st) continue;; esac
  { read u; read n; } < $q; st=$(cat $q.st 2>/dev/null || echo laeuft); sz=$(ls -l "$DL/$n" 2>/dev/null | awk '{print $5}')
  printf '{"id":"%s","name":"%s","url":"%s","state":"%s","size":"%s"},' "${q##*/}" "$(js "$n")" "$(js "$u")" "$st" "${sz:-0}"; done; }

# Spiegel: Ordner der Datenplatte per rsync ueber SSH zum Partner, Ziel dort /mnt/data/mirror/<host>.
# Die Schluessel beider Seiten gehen ueber die mit CLUSTER_KEY gesicherte API
pubkey() { dropbearkey -y -f $1 2>/dev/null | grep '^ssh-' | cut -d' ' -f1,2; }
mirror_push() { ( flock -n 7 || exit 0; e=; k=/cfg/dropbear/mirror_ed25519; mkdir -p /cfg/dropbear /tmp/mirror/.ssh
  [ -f $k ] || dropbearkey -t ed25519 -f $k >/dev/null 2>&1
  r=$(peer_call mirror_recv "from=$(hostname)&key=$(pubkey $k | sed 's/+/%2B/g; s/ /%20/g')"); hk=$(printf '%s' "$r" | sed -n 's/.*"hk":"\([^"]*\)".*/\1/p')
  if [ -z "$r" ]; then e="Partner nicht erreichbar"; elif [ -z "$hk" ]; then e="Partner lehnt ab: $r"
  elif [ "$(printf '%s' "$r" | sed -n 's/.*"s":"\([^"]*\)".*/\1/p')" != "$(sig "hk:$hk")" ]; then e="Antwort des Partners ist nicht echt"
  elif ! grep -q " /mnt/data " /proc/mounts; then e="Datenplatte nicht eingehaengt"
  else echo "$PEER_HOST $hk" > /tmp/mirror/.ssh/known_hosts
    r=$(cd /mnt/data && HOME=/tmp/mirror nice -n 10 rsync -aR --exclude=/mirror --exclude=/opt --exclude=/lost+found -e "dbclient -i $k" ${MIRROR_DIRS:-.} "root@$PEER_HOST:." 2>&1 </dev/null); rc=$?
    case $rc in 0|24) ;; *) e="unvollstaendig ($rc): $(printf '%s' "$r" | tail -3)";; esac; fi
  if [ -n "$e" ]; then notify "Spiegelung fehlgeschlagen" "$e"; else klog "spiegel: zu $PEER_HOST uebertragen"; date '+%F %T' > /tmp/mirror.last; fi ) 7>/tmp/mirror.lock; }
mirror_recv() { # host schluessel -> eigener Hostschluessel
  grep -q " /mnt/data .*rw," /proc/mounts || return 1
  l="command=\"/bin/sh /lib/mirror-recv.sh $1\",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding $2"
  [ "$(cat /cfg/peer_key 2>/dev/null)" = "$l" ] || echo "$l" > /cfg/peer_key
  start_base_services >/dev/null 2>&1; K=/cfg/dropbear; cfg_persistent || K=/tmp/dropbear; pubkey $K/host_ed25519; }

# Neuer Download: bei Verbund jeden zweiten an den Partner geben (lokal, wenn er nicht antwortet)
dl_route() { # url [dateiname] -> gibt "partner" oder "lokal" aus
  n=$(ls $DL/.q 2>/dev/null | grep -vc st)
  if [ "${DL_SPLIT:-1}" = 1 ] && [ -n "$PEER_HOST" ] && [ $((n % 2)) = 1 ]; then
    e=$(printf '%s' "$1" | sed 's/%/%25/g; s/&/%26/g; s/+/%2B/g; s/ /%20/g'); case "$(peer_call peer_dl "url=$e")" in *'"ok":true'*) echo partner; return 0;; esac; fi
  dl_start "$1" "$2" && echo lokal; }
# --- Windows-Freigabe: Samba aus Entware, Freigabe "data" = /mnt/data, dazu SHARES, Benutzer admin mit dem Web-Passwort ---
smb_users() { # Entware-glibc liest Konten aus /opt/etc
  grep -q '^admin:' /opt/etc/passwd || echo 'admin:x:1000:1000:admin:/mnt/data:/opt/bin/false' >> /opt/etc/passwd
  grep -q '^admin:' /opt/etc/group || echo 'admin:x:1000:' >> /opt/etc/group; touch /opt/etc/samba/smbpasswd; chmod 600 /opt/etc/samba/smbpasswd; }
smb_share() { printf '[%s]\n path = %s\n valid users = admin\n force user = root\n read only = %s\n' $1 $2 $3 >> /opt/etc/samba/smb.conf; }  # name pfad nur-lesen
smb_apply() { local e m t; s=/opt/etc/init.d/S91smb; [ -x /opt/sbin/smbd ] || return 0
  if [ "$SMB" != 1 ]; then killall smbd nmbd wsdd2 2>/dev/null; chmod -x $s /opt/etc/init.d/S*wsdd2 2>/dev/null; return 0; fi
  grep -qE " /mnt/(data|freigabe/[^ ]*) " /proc/mounts || pidof smbd >/dev/null || { klog "smb: keine freigegebene Platte eingehaengt, Freigabe nicht gestartet"; return 0; }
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
C
  # nur eingehaengte Platten freigeben, sonst schriebe Windows in den Arbeitsspeicher
  grep -q " /mnt/data " /proc/mounts && smb_share data /mnt/data no
  for e in $SHARES; do t=/mnt/freigabe/${e#*:}; m=$(awk -v t=$t '$2==t{split($4,o,",");print o[1]}' /proc/mounts); [ -n "$m" ] || continue
    smb_share ${e#*:} $t $([ $m = rw ] && echo no || echo yes)
    # die Sicherung bleibt nur ueber "backup" und nur lesend erreichbar
    [ "${e%%:*}" = "$BACKUP_DEV" ] && echo ' veto files = /Zy-Backup/' >> /opt/etc/samba/smb.conf; done
  [ -n "$BACKUP_DEV" ] && smb_share backup /mnt/backup yes
  printf '%s\n%s\n' "$WEB_PASS" "$WEB_PASS" | smbpasswd -a -s admin >/dev/null 2>&1
  if pidof smbd >/dev/null; then killall -HUP smbd; else smbd -D; nmbd -D; fi
  command -v wsdd2 >/dev/null && ! pidof wsdd2 >/dev/null && wsdd2 -d -N "$(echo "$HOSTNAME" | cut -c1-15)" 2>/dev/null; }
# --- WireGuard-Fernzugriff auf das NAS (10.77.0.1), Werkzeug wg aus Entware ---
# shortcut: nur das NAS selbst, nicht das ganze Heimnetz; dafuer braeuchte der Kernel Netfilter/NAT
WGD=/cfg/wg
wg_apply() { [ "$WG" = 1 ] && command -v wg >/dev/null || { ip link del wg0 2>/dev/null; return 0; }
  mkdir -p $WGD/peers; chmod 700 $WGD; [ -s $WGD/key ] || ( umask 077; wg genkey > $WGD/key )
  [ -e /sys/class/net/wg0 ] || { ip link add wg0 type wireguard && ip addr add 10.77.0.1/24 dev wg0 && ip link set wg0 up; } || return 1
  { printf '[Interface]\nPrivateKey = %s\nListenPort = %s\n' "$(cat $WGD/key)" "$WG_PORT"
    for p in $WGD/peers/*; do [ -f "$p" ] || continue; read pub psk a < $p; printf '[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s/32\n' $pub $psk $a; done; } > /tmp/wg.conf
  chmod 600 /tmp/wg.conf; wg syncconf wg0 /tmp/wg.conf; r=$?; rm -f /tmp/wg.conf; return $r; }
wg_add() { # name -> Client-Konfiguration (der private Schluessel wird nicht gespeichert)
  i=2; while grep -qs " 10.77.0.$i$" $WGD/peers/*; do i=$((i+1)); done; [ $i -le 254 ] || return 1
  k=$(wg genkey); psk=$(wg genpsk); ( umask 077; echo "$(echo $k | wg pubkey) $psk 10.77.0.$i" > $WGD/peers/$1 ); sync; wg_apply || return 1
  printf '[Interface]\nPrivateKey = %s\nAddress = 10.77.0.%s/32\n\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nEndpoint = %s:%s\nAllowedIPs = 10.77.0.1/32\nPersistentKeepalive = 25\n' $k $i "$(wg pubkey < $WGD/key)" $psk "$WG_HOST" "$WG_PORT"; }
# --- Werbeblocker: dnsmasq aus Entware als DNS-Server, Sperrliste im RAM ---
ADH=/tmp/ads.hosts
ad_update() { command -v dnsmasq >/dev/null || return 0
  wget -q -T 30 -O $ADH.dl "$AD_LIST" 2>/dev/null
  # server=/name/ beantwortet alle Anfragetypen (auch IPv6) samt Unterdomains mit "gibt es nicht", "#" = normal aufloesen
  awk -v a=" $AD_ALLOW " '($1=="0.0.0.0"||$1=="127.0.0.1")&&$2~/^[A-Za-z0-9_.-]+\.[A-Za-z]/&&!index(a," "$2" "){print "server=/"$2"/"}' $ADH.dl > $ADH.new; rm -f $ADH.dl
  [ $(wc -l < $ADH.new) -gt 100 ] && for x in $AD_ALLOW; do echo "server=/$x/#" >> $ADH.new; done
  [ $(wc -l < $ADH.new) -gt 100 ] || { rm -f $ADH.new; klog "werbeblocker: Sperrliste nicht ladbar, alte bleibt"; return 1; }
  mv $ADH.new $ADH; killall -HUP dnsmasq 2>/dev/null; klog "werbeblocker: $(wc -l < $ADH) Adressen gesperrt"; }
ad_apply() { command -v dnsmasq >/dev/null || return 0; chmod -x /opt/etc/init.d/S*dnsmasq 2>/dev/null; killall dnsmasq 2>/dev/null
  [ "$ADBLOCK" = 1 ] || { rm -f $ADH; return 0; }
  up=$AD_DNS; i=0; while [ -z "$up" ] && [ $i -lt 30 ]; do up=$(ip route | awk '/^default/{print $3; exit}'); [ -n "$up" ] || sleep 1; i=$((i+1)); done
  # erst starten, dann Liste laden: das NAS kann selbst sein DNS-Server sein. Fester Upstream statt resolv.conf gegen Schleifen
  touch $ADH; sleep 1; dnsmasq -C /dev/null -u root -x /tmp/dnsmasq.pid --no-hosts --servers-file=$ADH --no-resolv --server="$up" --local-service --domain-needed --cache-size=2000 || return 1
  ( ad_update ) >/dev/null 2>&1 & }
