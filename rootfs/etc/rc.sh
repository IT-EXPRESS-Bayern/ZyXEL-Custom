#!/bin/sh
# Systemstart (von busybox init als sysinit aufgerufen)
export PATH=/bin:/sbin:/usr/bin:/usr/sbin:/opt/bin:/opt/sbin
. /lib/nsa325.sh
# Hardware-Watchdog: haengt das System, startet es nach ~20 s neu
watchdog -T 20 -t 5 /dev/watchdog 2>/dev/null && klog "watchdog aktiv"
cfg_mount && klog "Einstellungen von NAND (rootfs2) geladen" || { mount -t tmpfs cfg /cfg; klog "Einstellungsspeicher nicht eingerichtet (nur RAM)"; }
cfg_load
apply_cpu; apply_leds
apply_net; klog "Netz: $NET_MODE"; apply_mtu &
netcon_start
apply_time
[ "$OPT_STORE" = nand ] && opt_mount && klog "Paketspeicher /opt von NAND (rootfs1)"
# Zugang vor den Platten: eine Dateisystem-Pruefung kann dauern
start_base_services; start_web; klog "Weboberflaeche auf Port $WEB_PORT"
mount_all; apply_spindown
buttons; smb_apply; start_opt
hotplug_loop >/dev/null 2>&1 &
( sleep 5; wg_apply; ad_apply; sleep 20; dl_resume ) >/dev/null 2>&1 &
[ -x /mnt/data/nsa325/rc.local ] && { klog "starte rc.local von Platte"; /mnt/data/nsa325/rc.local >/tmp/rc.local.log 2>&1 & }
# DynDNS: Update-URL des Anbieters (DuckDNS, dynv6, ipv64 ...) regelmaessig aufrufen
ddns_loop &
temp_guard &
apply_power; apply_schedule; ( sleep 120; disk_check ) &
# Herzschlag ins Kernel-Log (Netzwerk-Konsole)
( while :; do sleep 300; klog "hb up=$(cut -d' ' -f1 /proc/uptime)s load=$(cut -d' ' -f1 /proc/loadavg) mem=$(free | awk '/Mem/{print $3"/"$2}')"; done ) &
# Selbst-Absicherung: erst wenn Netz + Fernzugang laufen, den Einmal-Start fuer
# den naechsten Boot wieder auf unser System setzen. Haengt ein Start vorher,
# bootet das NAS danach automatisch Slot 1.
( sleep 90; cfg_load
  [ "$REARM" = 1 ] || { klog "rearm: abgeschaltet, naechster Boot = Slot 1"; exit; }
  ip -4 -o addr show eth0 | grep -q inet && netstat -tln | grep -qE ":($WEB_PORT|22|23) " || { klog "rearm: Netz/Zugang fehlt, NICHT neu gesetzt"; exit; }
  cur=$(fw_printenv -n bootcmd 2>/dev/null)
  if [ "$cur" = "run bootcmd_test" ]; then klog "rearm: schon gesetzt"
  elif [ "$cur" = "run bootcmd_stock" ] && fw_setenv bootcmd 'run bootcmd_test' && [ "$(fw_printenv -n bootcmd)" = "run bootcmd_test" ]; then klog "rearm: naechster Boot = eigenes System"
  else klog "rearm: unerwartetes bootcmd '$cur', nichts geaendert"; fi
) &
printf '#!/bin/sh\nfw_setenv bootcmd "run bootcmd_stock" && echo "Naechster Start: Slot 1 (reboot)"\n' > /bin/stock; chmod 755 /bin/stock
echo 1 > /sys/class/leds/nsa325:green:sys/brightness 2>/dev/null
[ "$BEEP" = 1 ] && beep_nas 120 1
echo "NSA325 $(uname -r) bereit: http://$(ip -4 -o addr show eth0 | awk '{print $4}' | cut -d/ -f1)/"
