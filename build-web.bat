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

:copy_to_backend
if exist "backend\public" rmdir /s /q "backend\public"
xcopy "build\web" "backend\public" /E /I /Y /Q >nul
exit /b %errorlevel%

:error
echo.
echo La construction a echoue.
exit /b 1
