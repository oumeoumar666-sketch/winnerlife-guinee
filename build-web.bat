@echo off
rem Construit la version web de WinnerLife (PC et iPhone via navigateur)
rem pour le backend public (Render, https://winnerlife-guin-e-2.onrender.com).
rem
rem Le build est copie dans backend\public : le backend le sert alors a la
rem racine, avec la meme origine que l'API (aucun CORS a configurer).
rem Redeployer le backend pour que Render serve cette version.
rem
rem CanvasKit est embarque dans le build (--no-web-resources-cdn) pour ne pas
rem dependre du CDN Google depuis la Guinee.
setlocal EnableExtensions
cd /d "%~dp0"

echo Construction de la version web WinnerLife (backend public)...
call flutter build web --release --no-web-resources-cdn --no-wasm-dry-run
if errorlevel 1 goto :error

call :copy_to_backend
if errorlevel 1 goto :error

echo.
echo Version web prete :
echo   %CD%\build\web
echo   %CD%\backend\public   (servi par le backend a la racine)
echo.
echo Pour l'essayer en local avec le backend local, utiliser build-web-local.bat.
exit /b 0

rem Copie d'abord dans backend\public.tmp : en cas d'echec ou d'interruption,
rem backend\public (servi par le backend) n'est jamais supprime ou incomplet.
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
