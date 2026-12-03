@echo off
setlocal
REM === Tunefy local relay (Windows CMD) ===
REM Lance le relay sur TON PC (IP non-datacenter => pas de bot-check YouTube).
REM L'app essaie 127.0.0.1:9877 EN PREMIER. Sur telephone : adb reverse (fait ici).
REM Pas de RELAY_KEY : le relay local est ouvert mais lie a 127.0.0.1 / adb reverse.

set PORT=9877
set RELAY_KEY=

REM Cookies YouTube locaux : sans eux yt-dlp est bot-checke et une recherche
REM par titre prend 75s au lieu de 36s (et echoue plus souvent).
if exist "%USERPROFILE%\cookies.txt" set COOKIES_PATH=%USERPROFILE%\cookies.txt

echo === Tunefy local relay ===

where python >nul 2>&1
if errorlevel 1 ( echo [ERREUR] python introuvable dans PATH. & pause & exit /b 1 )

where yt-dlp >nul 2>&1
if errorlevel 1 ( echo [ERREUR] yt-dlp introuvable. Installe : pip install -U yt-dlp & pause & exit /b 1 )

REM ferme une eventuelle instance deja sur 9877
for /f "tokens=5" %%p in ('netstat -aon ^| findstr :9877 ^| findstr LISTENING') do taskkill /PID %%p /F >nul 2>&1

REM adb reverse pour le telephone (si adb present + appareil)
where adb >nul 2>&1
if not errorlevel 1 (
  adb reverse tcp:9877 tcp:9877 2>nul
)

echo.
echo Relay : http://127.0.0.1:9877   (l'app s'y connecte toute seule)
echo Telephone USB : adb reverse tcp:9877 tcp:9877 applique.
echo Rebuild l'app Tunefy puis lis un son. Ctrl+C pour arreter.
echo.
python "%~dp0server\main.py"
