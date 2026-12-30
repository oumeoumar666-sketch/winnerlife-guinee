@echo off
rem Construit la version web pour le backend local (meme Wi-Fi).
rem API HTTP et Socket.IO pointent vers l'adresse LAN du PC : ouvrir
rem http://<adresse>:3000 depuis le navigateur du PC ou de l'iPhone.
rem
rem Le build local est copie dans backend\public (ecrase le build precedent).
rem AVANT de redeployer le backend sur Render, relancer build-web.bat pour
rem remettre le build de production.
setlocal EnableExtensions
cd /d "%~dp0"

set "LAN_IP="
for /f "usebackq delims=" %%i in (`powershell -NoProfile -Command "(Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -ne $null -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1).IPv4Address.IPAddress"`) do set "LAN_IP=%%i"
if not defined LAN_IP set "LAN_IP=192.168.1.177"
echo Adresse LAN detectee : %LAN_IP%

echo Construction de la version web WinnerLife (backend local)...
call flutter build web --release --no-web-resources-cdn --no-wasm-dry-run ^
  --dart-define=API_BASE_URL=http://%LAN_IP%:3000/api ^
  --dart-define=SOCKET_URL=http://%LAN_IP%:3000
if errorlevel 1 goto :error

call :copy_to_backend
if errorlevel 1 goto :error

echo.
echo Version web locale prete.
echo   1. Demarrer le backend : scripts\start-backend-local.bat
echo   2. PC    : http://%LAN_IP%:3000  (ou http://localhost:3000)
echo   3. iPhone: http://%LAN_IP%:3000  (Safari, meme Wi-Fi)
echo.
echo Penser a relancer build-web.bat avant tout redeploiement Render.
exit /b 0

rem Copie d'abord dans backend\public.tmp : en cas d'echec ou d'interruption,
rem backend\public n'est jamais supprime ou incomplet.
:copy_to_backend
echo Copie du build web vers backend\public...
if exist "backend\public.tmp" rmdir /s /q "backend\public.tmp"
robocopy "build\web" "backend\public.tmp" /E /NFL /NDL /NJH /NJS /NP /MT:8 /R:2 /W:2 >nul
if errorlevel 8 exit /b 1
if exist "backend\public" rmdir /s /q "backend\public"
move /y "backend\public.tmp" "backend\public" >nul
exit /b %errorlevel%

:error
echo.
echo La construction a echoue.
exit /b 1
