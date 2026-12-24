@echo off
rem Construit l'APK joueur pour le backend local (meme Wi-Fi).
rem API HTTP et Socket.IO doivent pointer vers le meme serveur.
rem L'adresse IPv4 du PC est detectee automatiquement ; elle peut aussi etre
rem changee ensuite dans l'application (bouton « Serveur » de la connexion).
setlocal EnableExtensions
cd /d "%~dp0"

set "LAN_IP="
for /f "usebackq delims=" %%i in (`powershell -NoProfile -Command "(Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1).IPv4Address.IPAddress"`) do set "LAN_IP=%%i"
if not defined LAN_IP set "LAN_IP=192.168.1.177"
echo Adresse LAN detectee : %LAN_IP%

echo Construction de l'APK joueur WinnerLife...
call flutter build apk --release ^
  --dart-define=API_BASE_URL=http://%LAN_IP%:3000/api ^
  --dart-define=SOCKET_URL=http://%LAN_IP%:3000
if errorlevel 1 goto :error

set "APK=build\app\outputs\flutter-apk\app-release.apk"
if not exist "%APK%" set "APK=build\app\outputs\apk\release\app-release.apk"
if not exist "%APK%" goto :error

copy /Y "%APK%" "%USERPROFILE%\Desktop\Winnerlife.1.7.apk" >nul
echo.
echo APK pret :
echo   %CD%\%APK%
echo   %USERPROFILE%\Desktop\Winnerlife.1.7.apk
exit /b 0

:error
echo.
echo La construction a echoue.
exit /b 1
