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
  [ -e /dev/ubi0 ] || ubiattach -m "$n" /dev/ubi_ctrl >/dev/null 2>&1 || return 1
  [ -e /dev/ubi0_0 ] || return 1
  mount -t ubifs ubi0:cfg /cfg 2>/dev/null
}
cfg_format() { # loescht rootfs2 und legt UBIFS an
  n=$(mtdnum rootfs2); [ -n "$n" ] || return 1
  umount /cfg 2>/dev/null; ubidetach -m "$n" /dev/ubi_ctrl 2>/dev/null
  cp $CFG /tmp/nsa325.conf.bak 2>/dev/null
  flash_eraseall -q /dev/mtd$n || return 1
  ubiattach -m "$n" /dev/ubi_ctrl || return 1
  ubimkvol /dev/ubi0 -N cfg -m || return 1
  mount -t ubifs ubi0:cfg /cfg || return 1
  [ -f /tmp/nsa325.conf.bak ] && cp /tmp/nsa325.conf.bak $CFG; sync
}

# --- Hardware ---
apply_cpu() { echo "$CPU_GOV" > /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null; }
spin_val() { m=${1:-0}; [ "$m" -le 0 ] && { echo 0; return; }; [ "$m" -le 20 ] && { echo $((m*12)); return; }; v=$((240+(m+29)/30)); [ $v -gt 251 ] && v=251; echo $v; }
apply_spindown() { v=$(spin_val "$SPINDOWN_MIN"); for d in /dev/sd?; do [ -b "$d" ] && hdparm -S "$v" "$d" >/dev/null 2>&1; done; }
led() { echo "$2" > "/sys/class/leds/$1/trigger" 2>/dev/null; }
apply_leds() {
  for l in /sys/class/leds/*; do echo none > $l/trigger 2>/dev/null; echo 0 > $l/brightness 2>/dev/null; done
  led nsa325:green:sys "$LED_SYS"
  led nsa325:green:hdd1 "$LED_HDD"; led nsa325:green:hdd2 "$LED_HDD"
  led nsa325:green:usb usbport 2>/dev/null
}
apply_net() {
  hostname "$HOSTNAME"; echo "$HOSTNAME" > /etc/hostname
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
    grep -q "^/dev/$d " /proc/mounts && continue
    t=$(blkid /dev/$d 2>/dev/null | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p')
    case "$t" in ext2|ext3|ext4|vfat|exfat|xfs|btrfs) ;; *) continue;; esac
    m=$(mount_mode $d); [ "$m" = off ] && continue
    mkdir -p /mnt/$d; mount -t "$t" -o "$m",noatime /dev/$d /mnt/$d 2>/dev/null && klog "$d ($t) $m eingehaengt"
  done
  [ -n "$DATA_DEV" ] && grep -q "^/dev/$DATA_DEV " /proc/mounts && { mkdir -p /mnt/data; mount --bind /mnt/$DATA_DEV /mnt/data; }
  if [ "$OPT_ON_DATA" = 1 ] && grep -q " /mnt/data .*rw," /proc/mounts; then mkdir -p /mnt/data/opt; mount --bind /mnt/data/opt /opt; fi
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
btn_action() { case "$1" in poweroff) klog "Taste: poweroff"; poweroff;; reboot) klog "Taste: reboot"; reboot;; stock) fw_setenv bootcmd 'run bootcmd_stock'; reboot;; usbcopy) usb_copy &;; esac; }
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
  klog "alarm: $1"; [ -n "$MAIL_TO" ] && [ -n "$MAIL_SMTP" ] || return 0
  { printf 'Subject: [%s] %s\nFrom: %s\nTo: %s\n\n%s\n' "$(hostname)" "$1" "${MAIL_FROM:-$MAIL_USER}" "$MAIL_TO" "$2"; } |
    sendmail -S "$MAIL_SMTP" ${MAIL_USER:+-au"$MAIL_USER"} ${MAIL_PASS:+-ap"$MAIL_PASS"} -f "${MAIL_FROM:-$MAIL_USER}" "$MAIL_TO" 2>/dev/null
}

# --- Temperatur: SoC-Sensor (kirkwood-thermal) oder hwmon; Warnung = rote LED blinkt + Mail, Grenze = herunterfahren ---
temp_now() { for s in /sys/class/thermal/thermal_zone*/temp /sys/class/hwmon/hwmon*/temp1_input; do [ -r "$s" ] && { echo $(( $(cat $s) / 1000 )); return; }; done
  v=$(i2cget -y 0 0x0a 0x07 2>/dev/null) && echo $((v)); }  # Gehaeuse-Controller (I2C 0x0a, Register 7 = Grad C)
temp_guard() { warned=; while :; do cfg_load; t=$(temp_now); [ -n "$t" ] || { sleep 300; continue; }
  if [ "$t" -ge "${TEMP_OFF:-85}" ]; then notify "Uebertemperatur ${t} C, fahre herunter" ""; sleep 5; poweroff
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

# --- Wake-on-LAN (ethtool aus Entware) ---
apply_wol() { [ "$WOL" = 1 ] && command -v ethtool >/dev/null && ethtool -s eth0 wol g 2>/dev/null; }

# --- Zeitplan: SCHEDULE="Mo-Fr 01:00 off; ..." -> crond; Einschalten braucht RTC-Wecker (rtcwake), sonst nur Aus ---
apply_schedule() { mkdir -p /var/spool/cron/crontabs; : > /var/spool/cron/crontabs/root
  [ -n "$SCHED_OFF" ] && echo "${SCHED_OFF#*:} ${SCHED_OFF%%:*} * * ${SCHED_DAYS:-*} . /lib/nsa325.sh; notify "Zeitplan: ausschalten" ""; poweroff" >> /var/spool/cron/crontabs/root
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