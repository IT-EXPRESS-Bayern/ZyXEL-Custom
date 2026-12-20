# Zy-DE-OS Installer fuer das ZyXEL NSA325 v2 (Windows PowerShell 5.1 oder 7)
# Aufruf:  irm https://raw.githubusercontent.com/IT-EXPRESS-Bayern/ZyXEL-Custom/main/install.ps1 | iex
#
# Ablauf: Backup der wichtigen NAND-Bereiche auf den PC -> Kernel in Slot 2 -> Probestart ->
# wenn das neue System laeuft, Kernel auch in Slot 1. Die Original-Firmware wird dabei ersetzt.

$ErrorActionPreference = 'Stop'
$Repo = 'IT-EXPRESS-Bayern/ZyXEL-Custom'
$Port = 8765

function Say($t, $c = 'Gray') { Write-Host $t -ForegroundColor $c }
function Fail($t) { Say "`nFEHLER: $t" Red; throw $t }
function Sha256File($p) { (Get-FileHash $p -Algorithm SHA256).Hash.ToLower() }
function Sha256Str($s) { $b = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($s)); -join ($b | ForEach-Object { $_.ToString('x2') }) }
function Test-Port($h, $p) { try { $c = New-Object Net.Sockets.TcpClient; $ok = $c.ConnectAsync($h, $p).Wait(2000) -and $c.Connected; $c.Close(); $ok } catch { $false } }
function LocalIp($nas) { $u = New-Object Net.Sockets.UdpClient; $u.Connect($nas, 80); $ip = $u.Client.LocalEndPoint.Address.ToString(); $u.Close(); $ip }

# --- Telnet mit Befehl-und-Endmarke ---
$script:T = $null; $script:S = $null
function Tn-Read([int]$ms, [string]$until) {
  $buf = New-Object Text.StringBuilder; $end = [DateTime]::Now.AddMilliseconds($ms); $b = New-Object byte[] 65536
  while ([DateTime]::Now -lt $end) {
    if ($script:S.DataAvailable) {
      $n = $script:S.Read($b, 0, $b.Length); $i = 0
      while ($i -lt $n) {
        if ($b[$i] -eq 255 -and $i + 2 -lt $n) { $cmd = $b[$i + 1]; $opt = $b[$i + 2]
          if ($cmd -eq 253) { $script:S.Write([byte[]](255, 252, $opt), 0, 3) } elseif ($cmd -eq 251) { $r = if ($opt -in 1, 3) { 253 } else { 254 }; $script:S.Write([byte[]](255, $r, $opt), 0, 3) }
          $i += 3 } else { [void]$buf.Append([char]$b[$i]); $i++ } }
      if ($until -and $buf.ToString().Contains($until)) { break }
    } else { Start-Sleep -Milliseconds 30 } }
  $buf.ToString() }
function Tn-Send($s) { $d = [Text.Encoding]::ASCII.GetBytes("$s`n"); $script:S.Write($d, 0, $d.Length) }
function Tn-Run($cmd, [int]$sec = 60) { # Marken mit '' im Befehl: das Echo der Eingabe (auch umgebrochen) enthaelt sie so nie
  $n = [Environment]::TickCount; Tn-Send "echo __S''$n; $cmd; echo __E''$n"; $o = Tn-Read ($sec * 1000) "__E$n`r"
  $a = $o.IndexOf("__S$n`r"); $e = $o.LastIndexOf("__E$n`r"); if ($a -lt 0 -or $e -lt $a) { Fail "Keine Antwort auf: $cmd" }
  $a += "__S$n`r".Length; $o.Substring($a, $e - $a) }
function Tn-Login($nas, $pass) {
  $script:T = New-Object Net.Sockets.TcpClient($nas, 23); $script:S = $script:T.GetStream()
  $o = Tn-Read 8000 'login:'; if (-not $o.Contains('login:')) { Fail 'Kein Login-Prompt per Telnet' }
  Tn-Send 'root'; $o = Tn-Read 5000 'assword:'; if ($o.Contains('assword:')) { Tn-Send $pass }
  $o = Tn-Read 6000 '#'; if (-not $o.Contains('#')) { Fail 'Telnet-Anmeldung fehlgeschlagen (root + Admin-Passwort)' } }

# --- Kleiner HTTP-Server, damit das NAS die Datei vom PC laden kann (alte Firmware kann kein HTTPS) ---
function Start-FileServer($file) {
  Start-Job -ArgumentList $file, $Port -ScriptBlock { param($f, $p)
    $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Any, $p); $l.Start(); $data = [IO.File]::ReadAllBytes($f)
    while ($true) { $c = $l.AcceptTcpClient(); $s = $c.GetStream(); $r = New-Object IO.StreamReader($s); while ($r.ReadLine()) {}
      $h = [Text.Encoding]::ASCII.GetBytes("HTTP/1.0 200 OK`r`nContent-Type: application/octet-stream`r`nContent-Length: $($data.Length)`r`n`r`n")
      $s.Write($h, 0, $h.Length); $s.Write($data, 0, $data.Length); $c.Close() } } }

# ============================================================================
Say "`nZy-DE-OS Installer fuer ZyXEL NSA325 v2`n" Cyan
$nas = Read-Host 'IP-Adresse des NAS'
if ($nas -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { Fail 'Ungueltige IP-Adresse' }
if (-not (Test-Port $nas 80)) { Fail "NAS $nas antwortet nicht auf Port 80" }
$sec = Read-Host 'Admin-Passwort des NAS' -AsSecureString
$pass = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
$work = Join-Path ([Environment]::GetFolderPath('MyDocuments')) "NSA325-$($nas.Replace('.','-'))"; New-Item -ItemType Directory -Force $work | Out-Null

# --- Neueste Version holen und pruefen ---
Say 'Lade neueste Version von GitHub ...'
$rel = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ 'User-Agent' = 'zy-de-os-installer' }
$img = Join-Path $work 'uImage'; $sums = Join-Path $work 'SHA256SUMS'
foreach ($a in $rel.assets) { if ($a.name -in 'uImage', 'SHA256SUMS') { Invoke-WebRequest $a.browser_download_url -OutFile (Join-Path $work $a.name) -UseBasicParsing } }
$want = ((Get-Content $sums | Select-String 'uImage').Line -split '\s+')[0]
if (-not $want -or (Sha256File $img) -ne $want) { Fail 'Pruefsumme des Downloads stimmt nicht' }
$size = (Get-Item $img).Length; Say "Version $($rel.tag_name), $size Byte, Pruefsumme ok" Green

# --- Laeuft schon Zy-DE-OS? Dann Update ueber die API ---
$info = $null; try { $info = Invoke-RestMethod "http://$nas/cgi-bin/api?a=info" -TimeoutSec 5 } catch {}
if ($info -and $info.build) {
  Say "Zy-DE-OS build $($info.build) gefunden: Update ueber die Weboberflaeche" Cyan
  $ws = New-Object Microsoft.PowerShell.Commands.WebRequestSession; $api = "http://$nas/cgi-bin/api?a="
  $n = (Invoke-RestMethod ($api + 'nonce') -WebSession $ws).n
  $r = Invoke-RestMethod ($api + 'login') -Method Post -WebSession $ws -Body @{ u = 'admin'; n = $n; h = (Sha256Str "${n}:$(Sha256Str "admin:$pass")") }
  if (-not $r.ok) { Fail $r.msg }
  $u = Invoke-RestMethod ($api + 'upload') -Method Post -InFile $img -WebSession $ws; if (-not $u.ok) { Fail $u.msg }
  $f = Invoke-RestMethod ($api + 'flash') -Method Post -WebSession $ws -Body @{ sha256 = $u.sha256; slot = 2 }; if (-not $f.ok) { Fail $f.msg }
  Say $f.msg Green; Invoke-RestMethod ($api + 'reboot') -Method Post -WebSession $ws -Body @{} | Out-Null
  Say "Neustart laeuft. In etwa 2 Minuten: http://$nas/" Green; return }

# --- Original-Firmware: Telnet oeffnen ---
if (-not (Test-Port $nas 23)) {
  Say 'Oeffne Telnet-Zugang der Original-Firmware ...'
  try { Invoke-WebRequest "http://$nas/zyxel/cgi-bin/remote_help-cgi?type=backdoor" -UseBasicParsing -TimeoutSec 10 | Out-Null } catch {}
  Start-Sleep 3
  if (-not (Test-Port $nas 23)) { Fail "Telnet (Port 23) ist zu. In der Weboberflaeche der Original-Firmware Telnet aktivieren und den Installer erneut starten." } }
Tn-Login $nas $pass
$model = Tn-Run 'cat /proc/cpuinfo | grep -c Feroceon; cat /proc/mtd | grep -c kernel_2'
if (($model -split "\s+" | Where-Object { $_ }) -join ',' -ne '1,1') { Fail 'Das Geraet sieht nicht wie ein NSA325 aus (Kirkwood + kernel_2 erwartet)' }

# --- Backup: U-Boot, Umgebung, key_store, info, etc (12,5 MB) als Hex ueber Telnet ---
Say "Sichere NAND-Bereiche mtd0-4 nach $work ..."
Add-Type -TypeDefinition 'public static class Hx { public static byte[] P(string s){ var o=new System.Collections.Generic.List<byte>(s.Length/2); int h=-1; foreach(char c in s){ int v = c>=48&&c<=57?c-48 : c>=97&&c<=102?c-87 : -1; if(v<0) continue; if(h<0) h=v; else { o.Add((byte)(h*16+v)); h=-1; } } return o.ToArray(); } }' -ErrorAction SilentlyContinue
foreach ($i in 0..4) {
  $hex = Tn-Run "od -An -v -tx1 /dev/mtd$i" 600; $bytes = [Hx]::P($hex)
  $md5 = (Tn-Run "dd if=/dev/mtd$i 2>/dev/null | md5sum").Trim().Split(' ')[0]
  $got = -join ([Security.Cryptography.MD5]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
  if ($got -ne $md5) { Fail "Backup mtd$i fehlerhaft" }
  [IO.File]::WriteAllBytes((Join-Path $work "mtd$i.bin"), $bytes); Say "  mtd$i ok ($($bytes.Length) Byte)" Green }
(Tn-Run 'fw_printenv') | Set-Content (Join-Path $work 'env-before.txt')
Say 'Backup fertig. mtd4 enthaelt Schluessel und Zugangsdaten: nicht weitergeben.' Yellow

# --- Kernel in Slot 2, Probestart ---
$confirm = Read-Host "Jetzt flashen? Die Original-Firmware wird nach erfolgreichem Test ersetzt. Zum Fortfahren JA eintippen"
if ($confirm -cne 'JA') { Say 'Abgebrochen, nichts geaendert.'; return }
$job = Start-FileServer $img; $pc = LocalIp $nas
try {
  Say 'Uebertrage Kernel ...'
  $h = (Tn-Run "cd /tmp && wget -q -O uImage http://${pc}:$Port/uImage && sha256sum uImage" 120).Trim().Split(' ')[0]
  if ($h -ne $want) { Fail 'Kernel kam beim NAS falsch an (Firewall? Port 8765 am PC freigeben)' }
  Say 'Schreibe Slot 2 ...'
  Tn-Run 'flash_eraseall -q /dev/mtd7 && nandwrite -p /dev/mtd7 /tmp/uImage' 180 | Out-Null
  $h = (Tn-Run "dd if=/dev/mtd7 bs=$size count=1 2>/dev/null | sha256sum").Trim().Split(' ')[0]
  if ($h -ne $want) { Fail 'Kontrolle von Slot 2 fehlgeschlagen. Nicht neu starten, Installer erneut ausfuehren.' }
  Tn-Run "fw_setenv bootcmd_stock 'nand read.e 0x2000000 `$(kernel_addr) 0xA00000; bootm 0x2000000'" | Out-Null
  Tn-Run "fw_setenv bootcmd_test 'setenv bootcmd run bootcmd_stock; saveenv; nand read.e 0x2000000 0x4640000 0xA00000; bootm 0x2000000; run bootcmd_stock'" | Out-Null
  Tn-Run "fw_setenv bootcmd 'run bootcmd_test'" | Out-Null
  $envNow = Tn-Run 'fw_printenv bootcmd bootcmd_test'
  if ($envNow -notmatch 'bootcmd=run bootcmd_test' -or $envNow -notmatch '0x4640000') { Fail 'U-Boot-Umgebung nicht korrekt gesetzt. NICHT neu starten.' }
  Say 'Probestart ...'; Tn-Send 'sync; reboot'; Start-Sleep 5; $script:T.Close()

  $ok = $false; foreach ($k in 1..40) { Start-Sleep 5; try { $i = Invoke-RestMethod "http://$nas/cgi-bin/api?a=info" -TimeoutSec 3; if ($i.build) { $ok = $true; break } } catch {} }
  if (-not $ok) { Fail "Das neue System meldet sich nicht. Netzstecker ziehen und wieder einstecken: die Original-Firmware startet wieder, nichts ist verloren." }
  Say "Zy-DE-OS build $($i.build) laeuft." Green

  # --- Slot 1 aus dem neuen System beschreiben (ersetzt die Original-Firmware) ---
  Say 'Warte auf Selbsttest (90 s) und schreibe dann Slot 1 ...'; Start-Sleep 100
  $ws = New-Object Microsoft.PowerShell.Commands.WebRequestSession; $api = "http://$nas/cgi-bin/api?a="
  $n = (Invoke-RestMethod ($api + 'nonce') -WebSession $ws).n
  Invoke-RestMethod ($api + 'login') -Method Post -WebSession $ws -Body @{ u = 'admin'; n = $n; h = (Sha256Str "${n}:$(Sha256Str 'admin:1234')") } | Out-Null
  $u = Invoke-RestMethod ($api + 'upload') -Method Post -InFile $img -WebSession $ws; if (-not $u.ok) { Fail $u.msg }
  $f = Invoke-RestMethod ($api + 'flash') -Method Post -WebSession $ws -Body @{ sha256 = $u.sha256; slot = 1 }; if (-not $f.ok) { Fail $f.msg }
  Say "`nFertig. Weboberflaeche: http://$nas/   Zugang: admin / 1234 (bitte sofort aendern)" Green
  Say "Backup liegt in $work" Gray
} finally { Stop-Job $job -ErrorAction SilentlyContinue; Remove-Job $job -Force -ErrorAction SilentlyContinue }
