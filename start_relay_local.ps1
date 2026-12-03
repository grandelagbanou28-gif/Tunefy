# === Tunefy local relay (PowerShell) ===
# Relay sur TON PC (IP non-datacenter => pas de bot-check YouTube).
# L'app essaie 127.0.0.1:9877 EN PREMIER. Sur telephone : adb reverse.
$ErrorActionPreference = 'Continue'

$env:PORT = '9877'
$env:RELAY_KEY = ''   # relay local ouvert mais lie a 127.0.0.1 / adb reverse

# Cookies YouTube locaux : sans eux yt-dlp est bot-checke et une recherche
# par titre prend 75s au lieu de 36s (et echoue plus souvent).
$cookieFile = Join-Path $env:USERPROFILE 'cookies.txt'
if (Test-Path $cookieFile) { $env:COOKIES_PATH = $cookieFile }

Write-Host "=== Tunefy local relay ===" -ForegroundColor Cyan

if (-not (Get-Command python -ErrorAction SilentlyContinue)) { Write-Error "python introuvable dans PATH."; exit 1 }
if (-not (Get-Command yt-dlp -ErrorAction SilentlyContinue)) { Write-Error "yt-dlp introuvable. Installe : pip install -U yt-dlp"; exit 1 }

# ferme une eventuelle instance deja sur 9877
Get-NetTCPConnection -LocalPort 9877 -State Listen -ErrorAction SilentlyContinue |
    ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }

# adb reverse pour le telephone (si adb present + appareil)
if (Get-Command adb -ErrorAction SilentlyContinue) { adb reverse tcp:9877 tcp:9877 2>$null }

Write-Host "Relay : http://127.0.0.1:9877   (l'app s'y connecte toute seule)"
Write-Host "Telephone USB : adb reverse tcp:9877 tcp:9877 applique."
Write-Host "Rebuild l'app Tunefy puis lis un son. Ctrl+C pour arreter.`n"

python "$PSScriptRoot\server\main.py"
