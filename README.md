# Zy-DE-OS · Custom-Firmware für das ZyXEL NSA325 v2

[![Build](https://github.com/IT-EXPRESS-Bayern/ZyXEL-Custom/actions/workflows/build.yml/badge.svg)](https://github.com/IT-EXPRESS-Bayern/ZyXEL-Custom/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/IT-EXPRESS-Bayern/ZyXEL-Custom?include_prereleases&label=Release)](https://github.com/IT-EXPRESS-Bayern/ZyXEL-Custom/releases)
[![Lizenz: GPL-2.0](https://img.shields.io/badge/Lizenz-GPL--2.0-blue.svg)](LICENSE)
[![Linux](https://img.shields.io/badge/Linux-7.4-informational?logo=linux&logoColor=white)](https://kernel.org)
[![Plattform](https://img.shields.io/badge/SoC-Marvell%20Kirkwood%2088F6282-lightgrey)](#hardware)
[![BusyBox](https://img.shields.io/badge/BusyBox-1.37-success)](https://busybox.net)

Ein schlankes, aktuelles System für das **ZyXEL NSA325 v2**: Mainline-Linux, BusyBox im Initramfs und eine
moderne Weboberfläche. Kein Ballast, keine Hintertür, komplett aus dem NAND startbar. Das Gerät braucht im
Leerlauf rund 20 MB RAM und hat eine Last von etwa 0,02.

> **Achtung:** Das Flashen ersetzt die Original-Firmware. Ohne seriellen 3,3-V-Adapter gibt es keinen Rückweg,
> wenn ein Kernel in beiden Slots nicht startet. Vorher ein **komplettes NAND-Backup** anlegen (siehe unten).

---

## Inhalt

- [Funktionen](#funktionen)
- [Hardware](#hardware)
- [Installation](#installation)
- [Erste Schritte](#erste-schritte)
- [Updates](#updates)
- [Selbst bauen](#selbst-bauen)
- [Aufbau](#aufbau)
- [Weboberfläche und API](#weboberfläche-und-api)
- [Verbund aus zwei Geräten](#verbund-aus-zwei-geräten)
- [Sicherheit](#sicherheit)
- [Bekannte Einschränkungen](#bekannte-einschränkungen)
- [Lizenz](#lizenz)

## Funktionen

| Bereich | Was geht |
|---|---|
| **Bedienung** | Einfache Ansicht für den Alltag, Expertenansicht mit allen Einstellungen, Umschalten oben rechts |
| **Einrichtung** | Assistent beim ersten Aufruf: Name, Passwort, Datenplatte, Netzwerkfreigabe |
| **Freigabe** | Datenplatte als Netzlaufwerk für Windows, macOS und Linux (Samba, SMB2/3), sichtbar in der Netzwerkumgebung. Weitere Platten, auch per USB, jeweils als eigene Freigabe |
| **Übersicht** | Geräteansicht mit Live-LEDs, Zustandsbewertung, Last/RAM/Netz als Live-Diagramme, Ereignisse |
| **Speicher** | Partitionen ro/rw/aus, Datenplatte wählen, leere Platten und Partitionen mit ext4 formatieren, Spindown |
| **Sicherung** | Täglich auf eine zweite oder USB-Platte, nur neue und geänderte Dateien, ältere Versionen bleiben erhalten |
| **USB** | Datenträger werden beim Einstecken eingehängt (ext4, FAT, exFAT, NTFS), standardmäßig nur lesend |
| **Fernzugriff** | WireGuard mit QR-Code für Handy und Laptop, Zugriff auf das NAS selbst |
| **Werbeblocker** | NAS als DNS-Server, der Werbung und Tracker für das ganze Heimnetz sperrt |
| **Netzwerk** | DHCP oder statisch, NTP, Zeitzone, DynDNS (DuckDNS, dynv6, ipv64 …) |
| **Zugang** | Web-Login mit Challenge-Response, Sperre nach Fehlversuchen, SSH (Dropbear, nur Schlüssel) |
| **Dienste** | Entware (ARMv5): DLNA, SMART, BitTorrent und mehr per Klick |
| **Hardware** | CPU-Governor, LEDs, Tasten (Power, Reset, Copy), Temperaturschutz |
| **Copy-Taste** | USB-Datenträger per Knopfdruck auf die Datenplatte kopieren |
| **Überwachung** | E-Mail-Alarme, SMART und defekte Sektoren, volle Platten, Dateisystem-Prüfung beim Start, USV (NUT), Zeitplan, Wake-on-LAN |
| **System** | Zwei Kernel-Slots, Update per Klick von GitHub, Upload, Adresse oder Installer |
| **Einstellungen** | Dauerhaft als UBIFS im NAND, Sicherung und Wiederherstellung als Datei |
| **Verbund** | Zwei Geräte koppeln: Downloads verteilen, Daten spiegeln |
| **Downloads** | aria2-kompatible Schnittstelle für Browser-Erweiterungen |
| **Werkzeuge** | Terminal und Kernel-Protokoll im Browser, Befehlssuche mit Strg+K |

## Hardware

| | |
|---|---|
| Gerät | ZyXEL NSA325 v2 |
| SoC | Marvell Kirkwood 88F6282, 1,6 GHz |
| RAM / NAND | 512 MB / 128 MB |
| Anschlüsse | 2× SATA, 2× USB 2.0, 1× USB 3.0 (PCIe), Gigabit-Ethernet |

### NAND-Layout

| mtd | Name | Größe | Verwendung |
|---|---|---|---|
| 0 | uboot | 1 MB | Bootloader (schreibgeschützt) |
| 1 | uboot_env | 512 KB | U-Boot-Umgebung |
| 2–4 | key_store, info, etc | | Daten der Original-Firmware |
| 5 | kernel_1 | 10 MB | Kernel-Slot 1 |
| 6 | rootfs1 | 48 MB | Pakete (UBIFS, /opt) |
| 7 | kernel_2 | 10 MB | Kernel-Slot 2 |
| 8 | rootfs2 | 48 MB | Einstellungen (UBIFS) |

## Installation

### Ein Befehl

Der Installer läuft auf dem eigenen Rechner. Er fragt nur nach der **IP-Adresse** und dem **Admin-Passwort**
des NAS und richtet dann alles selbst ein.

**Windows** (PowerShell):

```powershell
irm https://raw.githubusercontent.com/IT-EXPRESS-Bayern/ZyXEL-Custom/main/install.ps1 | iex
```

**macOS / Linux** (Terminal, Python 3):

```sh
curl -fsSLo zy-install.py https://raw.githubusercontent.com/IT-EXPRESS-Bayern/ZyXEL-Custom/main/install.py && python3 zy-install.py
```

Was der Installer macht:

1. Lädt das neueste Release von GitHub und prüft die SHA-256-Summe.
2. Öffnet den Telnet-Zugang der Original-Firmware und meldet sich als `root` an.
3. Sichert U-Boot, U-Boot-Umgebung, `key_store`, `info` und `etc` (mtd0–4) in den Ordner `NSA325-<ip>` im
   Benutzerverzeichnis. Jede Datei wird gegen eine Prüfsumme auf dem NAS kontrolliert.
4. Fragt einmal nach (**JA** eintippen) und schreibt den Kernel in **Slot 2**.
5. Setzt die U-Boot-Umgebung für einen Einmal-Start und startet neu.
6. Meldet sich das neue System, schreibt er den Kernel auch in **Slot 1**. Damit ist die Original-Firmware ersetzt.

Hängt der Probestart, einfach den Netzstecker ziehen und wieder einstecken: die Original-Firmware startet
wieder, nichts ist verloren. Läuft bereits Zy-DE-OS, spielt derselbe Befehl nur das Update ein.

Danach `http://<nas>/` im Browser öffnen und mit **admin / 1234** anmelden. Der Einrichtungsassistent startet
von selbst, siehe [Erste Schritte](#erste-schritte).

Der Rechner muss für die Übertragung Port 8765 annehmen. Windows fragt beim ersten Mal nach der Firewall-Freigabe.

### Manuell

<details>
<summary>Schritt für Schritt per Telnet</summary>

```sh
# Backup
for i in 0 1 2 3 4 5 6 7 8; do nanddump -f /tmp/mtd$i.bin /dev/mtd$i; done
fw_printenv > /tmp/env-before.txt

# U-Boot-Umgebung
fw_setenv bootcmd_stock 'nand read.e 0x2000000 $(kernel_addr) 0xA00000; bootm 0x2000000'
fw_setenv bootcmd_test  'setenv bootcmd run bootcmd_stock; saveenv; nand read.e 0x2000000 0x4640000 0xA00000; bootm 0x2000000; run bootcmd_stock'

# Slot 2 + Probestart
cd /tmp && wget http://<pc>:8765/uImage && sha256sum uImage
flash_eraseall -q /dev/mtd7 && nandwrite -p /dev/mtd7 /tmp/uImage
fw_setenv bootcmd 'run bootcmd_test'; sync; reboot

# Wenn mehrere Neustarts sauber laufen: Slot 1 (Weboberfläche, System → Kernel-Update) oder
flash_eraseall -q /dev/mtd5 && nandwrite -p /dev/mtd5 /tmp/uImage
```
</details>

## Erste Schritte

Beim ersten Aufruf der Weboberfläche führt ein Assistent durch die Einrichtung:

1. **Gerätename:** So erscheint das NAS im Netzwerk.
2. **Zugang:** Eigenes Passwort statt 1234, dieser Schritt ist Pflicht. Telnet ist ab Werk aus.
3. **Speicher:** Einstellungsspeicher im internen Flash anlegen, Datenplatte wählen und beschreibbar machen.
4. **Netzwerkfreigabe:** Installiert Samba (rund 25 MB, braucht Internet) in den internen Speicher und gibt die
   Datenplatte frei.

Danach ist die Platte erreichbar unter `\\<nas>\data` (Windows-Explorer) bzw. `smb://<nas>/data` (Finder,
Linux), Benutzer `admin` mit dem Web-Passwort. Ändert man das Web-Passwort, ändert sich das Freigabe-Passwort mit.

**Weitere Platten freigeben:** Unter *Speicher* bei der Partition auf *Freigeben* klicken und einen Namen vergeben, zum
Beispiel `hdd` oder `ssd`. Jede Platte ist dann einzeln unter `\\<nas>\<name>` erreichbar und lässt sich in Windows als
eigenes Laufwerk einbinden. Zum Schreiben den Modus auf *lesen + schreiben* stellen. Freigabe, Modus und Datenplatte hängen
an der Kennung (UUID) des Dateisystems und bleiben deshalb auch an einem anderen USB-Anschluss erhalten. Die Copy-Taste überspringt
freigegebene Platten.

Die Oberfläche startet in der **einfachen Ansicht** mit Übersicht, Speicher, Diensten und System. Oben rechts
lässt sich auf **Experte** umschalten: dann kommen Netzwerk, Hardware, Verbund, Terminal und Protokoll dazu.
Sobald ein eigenes Passwort gesetzt ist, lässt sich der Assistent überspringen und jederzeit unter *System* erneut starten.

## Updates

- **Ein Klick:** *System → Auf Updates prüfen* vergleicht mit dem neuesten Release. Der Browser holt die Prüfsumme von
  GitHub, das NAS lädt die Datei, und nur bei Übereinstimmung lässt sie sich installieren.
- **Weboberfläche:** *System → Kernel-Update*, Datei hineinziehen oder eine Adresse angeben. Die Prüfsumme wird
  vor und nach dem Schreiben verglichen.
- **Installer:** Derselbe Befehl wie bei der Installation erkennt Zy-DE-OS und spielt das neueste Release ein.

Ein neuer Kernel wird einmal zur Probe gestartet. Hängt er, startet nach dem Ziehen des Netzsteckers Slot 1.

## Selbst bauen

Jeder Push baut automatisch über GitHub Actions. Ein Tag `v*` erzeugt ein Release mit `uImage`, `SHA256SUMS`
und der verwendeten Kernel-Konfiguration.

Lokal unter Debian/Ubuntu:

```sh
sudo apt install gcc-arm-linux-gnueabi make bc bison flex libssl-dev cpio u-boot-tools wget bzip2 xz-utils file
KVER=7.4-rc7 BUILD=1 sh build.sh
ls out/   # uImage, SHA256SUMS, kernel.config
```

Wichtig: Das `uImage` muss mit **Load/Entry 0x02000040** erstellt werden. Das Original-U-Boot liegt bei
`0x600000` im RAM. Mit der üblichen Adresse `0x8000` überschreibt `bootm` sich ab etwa 6 MB selbst.

Kernel-Optionen zusätzlich zu `mvebu_v5_defconfig` stehen in [`kernel-options.sh`](kernel-options.sh).
Alles ist fest eingebaut, es gibt keine Module. `/proc/config.gz` ist aktiv.

## Aufbau

```
build.sh                    Build von BusyBox, Dropbear, fw_printenv, e2fsprogs, rsync, Kernel und uImage
kernel-options.sh           Kernel-Optionen
rootfs/init                 PID 1
rootfs/etc/rc.sh            Systemstart: Watchdog, Netz, Platten, Dienste, Slot-Rearm
rootfs/etc/nsa325.defaults  Standardwerte (eigene Werte: /cfg/nsa325.conf)
rootfs/lib/nsa325.sh        Funktionen: Netz, Platten, Dienste, Verbund, Downloads, Überwachung
rootfs/www/                 Weboberfläche, Login, JSON-API, aria2-Schnittstelle
```

## Weboberfläche und API

Die Oberfläche ist eine einzelne HTML-Datei ohne externe Abhängigkeiten. Alle Funktionen laufen über
`/cgi-bin/api?a=<aktion>` und liefern JSON. Zum Beispiel:

| Aktion | Zweck |
|---|---|
| `status` | Laufzeit, Last, Speicher, Netz, Platten, LEDs, Dienste |
| `config` / `config_set` | Einstellungen lesen und schreiben |
| `mount`, `mkfs`, `fsck`, `data_dev`, `backup_now` | Speicher und Sicherung |
| `cfg_format`, `opt_format` | Einstellungs- und Paketspeicher im NAND anlegen |
| `smb_install` | Samba installieren und Freigabe starten |
| `share` | Platte unter eigenem Namen freigeben (`dev`, `name`; leerer Name hebt auf) |
| `upload`, `update_url`, `flash` | Kernel-Update |
| `backup`, `restore` | Einstellungen sichern |
| `cluster`, `cluster_join`, `dl_add` | Verbund und Downloads |
| `tool_install`, `wg_info`, `wg_add`, `wg_del` | WireGuard und Werbeblocker |

Ohne gültige Sitzung antwortet die API mit `{"auth":true}`.

## Verbund aus zwei Geräten

1. Auf Gerät A unter *Verbund* einen Schlüssel erzeugen.
2. Auf Gerät B die Adresse von A und den Schlüssel eintragen.

Danach werden Downloads abwechselnd auf beide Geräte verteilt (doppelter Gesamtdurchsatz bei zwei Leitungen).
Ordner lassen sich nachts zum Partner spiegeln (rsync über SSH, nur Änderungen, beide ab Build 20). Jede Anfrage zwischen den Geräten ist mit Zeitstempel und
Prüfsumme gesichert und nur einmal gültig.

## Sicherheit

- Beim Anmelden verlässt das Passwort den Browser nie im Klartext (Challenge-Response mit SHA-256 und Einmal-Nonce).
  Nur beim Ändern wird das neue Passwort einmal unverschlüsselt im LAN übertragen.
- Sitzungen als `HttpOnly`-Cookie mit `SameSite=Strict`.
- Nach fünf falschen Anmeldungen sperrt das NAS die Adresse für fünf Minuten.
- SSH nur mit Schlüssel. Telnet ist ab Werk aus und verlangt das Web-Passwort, überträgt es aber unverschlüsselt.
  Bis Build 19 (v0.1.1) war Telnet ab Werk an und ohne Passwort: bitte aktualisieren.
- Die U-Boot-Partition ist im Kernel schreibgeschützt.
- Die SSH-Hintertür der Original-Firmware gibt es hier nicht.

HTTP ist im LAN unverschlüsselt. Für Zugriff von außen WireGuard verwenden, nicht die Weboberfläche freigeben.

## Bekannte Einschränkungen

- Das System läuft bisher auf einem Gerät. Der Installer wurde noch nicht gegen eine unveränderte
  Original-Firmware getestet. Wer ganz sicher gehen will, hat einen seriellen
  3,3-V-Adapter griffbereit.
- Der Gehäuse-Controller bestätigt Einstellungen nicht. Verhalten nach Stromausfall und Wake-on-LAN sind
  deshalb nicht überprüfbar. Den Lüfter regelt er selbst.
- Die Netzwerkfreigabe erzwingt keine Verschlüsselung. Sie ist fürs Heimnetz gedacht, nicht fürs Internet.
- Der Spiegel löscht beim Partner nichts und wurde bisher nur auf einem Gerät gegen sich selbst getestet.
- Downloads hinter einem Login (Cookies) lädt weiter der PC.
- WireGuard führt nur zum NAS, nicht zu anderen Geräten im Heimnetz. IPv6 ist im Kernel nicht enthalten.
- E-Mail-Alarme sind nur über Port 465 verschlüsselt, STARTTLS (Port 587) geht nicht.

## Lizenz

GPL-2.0, wie Linux und BusyBox. Siehe [LICENSE](LICENSE).
ZyXEL und NSA325 sind Marken ihrer Inhaber. Dieses Projekt steht in keiner Verbindung zu ZyXEL.
