#!/usr/bin/env python3
"""Zy-DE-OS Installer fuer das ZyXEL NSA325 v2 (macOS, Linux, auch Windows mit Python 3).

Aufruf:
  curl -fsSLo zy-install.py https://raw.githubusercontent.com/IT-EXPRESS-Bayern/ZyXEL-Custom/main/install.py && python3 zy-install.py

Ablauf: Backup der wichtigen NAND-Bereiche -> Kernel in Slot 2 -> Probestart -> Kernel auch in Slot 1.
"""
import getpass, hashlib, http.cookiejar, http.server, json, os, re, socket, socketserver, sys, threading, time, urllib.parse, urllib.request

REPO = 'IT-EXPRESS-Bayern/ZyXEL-Custom'
PORT = 8765


def say(t, c=''):
    col = {'g': '\033[32m', 'r': '\033[31m', 'y': '\033[33m', 'c': '\033[36m'}.get(c, '')
    print(f'{col}{t}\033[0m' if col and sys.stdout.isatty() else t, flush=True)


def fail(t):
    say(f'\nFEHLER: {t}', 'r'); sys.exit(1)


def sha(b): return hashlib.sha256(b).hexdigest()
def shs(s): return sha(s.encode())


def port_open(h, p):
    try:
        socket.create_connection((h, p), 2).close(); return True
    except OSError:
        return False


def local_ip(nas):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect((nas, 80)); ip = s.getsockname()[0]; s.close(); return ip


def get(url, timeout=30, data=None, opener=None):
    req = urllib.request.Request(url, data=data, headers={'User-Agent': 'zy-de-os-installer'})
    return (opener or urllib.request.build_opener()).open(req, timeout=timeout).read()


class Telnet:
    """Minimaler Telnet-Client: lehnt alle Optionen ab, Befehle mit Endmarke."""
    def __init__(self, host):
        self.s = socket.create_connection((host, 23), 10); self.s.settimeout(0.3)

    def read(self, sec, until=None):
        out, end = bytearray(), time.time() + sec
        while time.time() < end:
            try:
                d = self.s.recv(65536)
            except socket.timeout:
                continue
            if not d:
                break
            i = 0
            while i < len(d):
                if d[i] == 255 and i + 2 < len(d) and d[i + 1] in (251, 252, 253, 254):
                    cmd, opt = d[i + 1], d[i + 2]
                    if cmd == 253: self.s.sendall(bytes([255, 252, opt]))
                    elif cmd == 251: self.s.sendall(bytes([255, 253 if opt in (1, 3) else 254, opt]))
                    i += 3
                else:
                    out.append(d[i]); i += 1
            if until and until.encode() in out:
                break
        return out.decode('latin-1')

    def send(self, line): self.s.sendall((line + '\n').encode())

    def run(self, cmd, sec=60):
        # Marken mit '' im Befehl: das Echo der Eingabe (auch umgebrochen) enthaelt sie so nie
        n = int(time.time() * 1000)
        self.send(f"echo __S''{n}; {cmd}; echo __E''{n}")
        o = self.read(sec, f'__E{n}\r')
        if f'__S{n}\r' not in o or f'__E{n}\r' not in o:
            fail(f'Keine Antwort auf: {cmd}')
        return o.split(f'__S{n}\r', 1)[1].split(f'__E{n}\r', 1)[0]

    def login(self, pw):
        if 'login:' not in self.read(8, 'login:'): fail('Kein Login-Prompt per Telnet')
        self.send('root')
        if 'assword:' in self.read(5, 'assword:'): self.send(pw)
        if '#' not in self.read(6, '#'): fail('Telnet-Anmeldung fehlgeschlagen (root + Admin-Passwort)')


def api_session(nas, pw):
    jar = http.cookiejar.CookieJar(); op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
    base = f'http://{nas}/cgi-bin/api?a='
    call = lambda a, data=None, raw=False: json.loads(get(base + a, 120, data if raw or data is None else urllib.parse.urlencode(data).encode(), op))
    n = call('nonce')['n']
    r = call('login', {'u': 'admin', 'n': n, 'h': shs(f'{n}:{shs("admin:" + pw)}')})
    if not r.get('ok'): fail(r.get('msg', 'Anmeldung fehlgeschlagen'))
    return call


def flash_api(call, img, slot):
    u = call('upload', img, raw=True)
    if not u.get('ok'): fail(u.get('msg'))
    f = call('flash', {'sha256': u['sha256'], 'slot': slot})
    if not f.get('ok'): fail(f.get('msg'))
    say(f['msg'], 'g')


def main():
    say('\nZy-DE-OS Installer fuer ZyXEL NSA325 v2\n', 'c')
    nas = input('IP-Adresse des NAS: ').strip()
    if not re.fullmatch(r'\d{1,3}(\.\d{1,3}){3}', nas): fail('Ungueltige IP-Adresse')
    if not port_open(nas, 80): fail(f'NAS {nas} antwortet nicht auf Port 80')
    pw = getpass.getpass('Admin-Passwort des NAS: ')
    work = os.path.join(os.path.expanduser('~'), f'NSA325-{nas.replace(".", "-")}'); os.makedirs(work, exist_ok=True)

    say('Lade neueste Version von GitHub ...')
    rel = json.loads(get(f'https://api.github.com/repos/{REPO}/releases/latest'))
    files = {a['name']: get(a['browser_download_url'], 300) for a in rel['assets'] if a['name'] in ('uImage', 'SHA256SUMS')}
    if 'uImage' not in files: fail('Release enthaelt kein uImage')
    want = re.search(r'([0-9a-f]{64})\s+\*?uImage', files['SHA256SUMS'].decode()).group(1)
    img = files['uImage']
    if sha(img) != want: fail('Pruefsumme des Downloads stimmt nicht')
    open(os.path.join(work, 'uImage'), 'wb').write(img)
    say(f'Version {rel["tag_name"]}, {len(img)} Byte, Pruefsumme ok', 'g')

    # Laeuft schon Zy-DE-OS? Dann Update ueber die API
    try:
        info = json.loads(get(f'http://{nas}/cgi-bin/api?a=info', 5))
    except Exception:
        info = {}
    if info.get('build'):
        say(f'Zy-DE-OS build {info["build"]} gefunden: Update ueber die Weboberflaeche', 'c')
        call = api_session(nas, pw); flash_api(call, img, 2); call('reboot', {})
        say(f'Neustart laeuft. In etwa 2 Minuten: http://{nas}/', 'g'); return

    # Original-Firmware: Telnet oeffnen
    if not port_open(nas, 23):
        say('Oeffne Telnet-Zugang der Original-Firmware ...')
        try: get(f'http://{nas}/zyxel/cgi-bin/remote_help-cgi?type=backdoor', 10)
        except Exception: pass
        time.sleep(3)
        if not port_open(nas, 23):
            fail('Telnet (Port 23) ist zu. In der Weboberflaeche der Original-Firmware Telnet aktivieren und erneut starten.')
    t = Telnet(nas); t.login(pw)
    if t.run('cat /proc/cpuinfo | grep -c Feroceon; cat /proc/mtd | grep -c kernel_2').split() != ['1', '1']:
        fail('Das Geraet sieht nicht wie ein NSA325 aus')

    say(f'Sichere NAND-Bereiche mtd0-4 nach {work} ...')
    for i in range(5):
        data = bytes.fromhex(re.sub(r'[^0-9a-f]', '', t.run(f'od -An -v -tx1 /dev/mtd{i}', 600)))
        if hashlib.md5(data).hexdigest() != t.run(f'dd if=/dev/mtd{i} 2>/dev/null | md5sum').split()[0]:
            fail(f'Backup mtd{i} fehlerhaft')
        open(os.path.join(work, f'mtd{i}.bin'), 'wb').write(data); say(f'  mtd{i} ok ({len(data)} Byte)', 'g')
    open(os.path.join(work, 'env-before.txt'), 'w').write(t.run('fw_printenv'))
    say('Backup fertig. mtd4 enthaelt Schluessel und Zugangsdaten: nicht weitergeben.', 'y')

    if input('Jetzt flashen? Die Original-Firmware wird nach erfolgreichem Test ersetzt. Zum Fortfahren JA eintippen: ') != 'JA':
        say('Abgebrochen, nichts geaendert.'); return

    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200); self.send_header('Content-Length', str(len(img))); self.end_headers(); self.wfile.write(img)
        def log_message(self, *a): pass
    srv = socketserver.TCPServer(('', PORT), H); threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        say('Uebertrage Kernel ...')
        if t.run(f'cd /tmp && wget -q -O uImage http://{local_ip(nas)}:{PORT}/uImage && sha256sum uImage', 120).split()[:1] != [want]:
            fail(f'Kernel kam beim NAS falsch an (Firewall? Port {PORT} am Rechner freigeben)')
        say('Schreibe Slot 2 ...')
        t.run('flash_eraseall -q /dev/mtd7 && nandwrite -p /dev/mtd7 /tmp/uImage', 180)
        if t.run(f'dd if=/dev/mtd7 bs={len(img)} count=1 2>/dev/null | sha256sum').split()[:1] != [want]:
            fail('Kontrolle von Slot 2 fehlgeschlagen. Nicht neu starten, Installer erneut ausfuehren.')
        t.run("fw_setenv bootcmd_stock 'nand read.e 0x2000000 $(kernel_addr) 0xA00000; bootm 0x2000000'")
        t.run("fw_setenv bootcmd_test 'setenv bootcmd run bootcmd_stock; saveenv; nand read.e 0x2000000 0x4640000 0xA00000; bootm 0x2000000; run bootcmd_stock'")
        t.run("fw_setenv bootcmd 'run bootcmd_test'")
        e = t.run('fw_printenv bootcmd bootcmd_test')
        if 'bootcmd=run bootcmd_test' not in e or '0x4640000' not in e: fail('U-Boot-Umgebung nicht korrekt gesetzt. NICHT neu starten.')
        say('Probestart ...'); t.send('sync; reboot'); time.sleep(5)
    finally:
        srv.shutdown()

    for _ in range(40):
        time.sleep(5)
        try:
            info = json.loads(get(f'http://{nas}/cgi-bin/api?a=info', 3))
            if info.get('build'): break
        except Exception:
            pass
    else:
        fail('Das neue System meldet sich nicht. Netzstecker ziehen und wieder einstecken: die Original-Firmware startet wieder.')
    say(f'Zy-DE-OS build {info["build"]} laeuft.', 'g')

    say('Warte auf Selbsttest (90 s) und schreibe dann Slot 1 ...'); time.sleep(100)
    flash_api(api_session(nas, '1234'), img, 1)
    say(f'\nFertig. Weboberflaeche: http://{nas}/   Zugang: admin / 1234 (bitte sofort aendern)', 'g')
    say(f'Backup liegt in {work}')


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        say('\nAbgebrochen.')
