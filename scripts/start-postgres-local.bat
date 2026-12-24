@echo off
rem Démarre PostgreSQL local WinnerLife s'il n'est pas déjà actif.
setlocal
set "PGROOT=%LOCALAPPDATA%\WinnerLife"
set "PGBIN=%PGROOT%\pgsql\bin"

if not exist "%PGBIN%\pg_ctl.exe" (
  echo PostgreSQL local introuvable.
  echo Lancez d'abord scripts\setup-postgres-local.bat
  exit /b 1
)

"%PGBIN%\pg_isready.exe" -h 127.0.0.1 -p 5432 >nul 2>&1
if %errorlevel%==0 (
  echo PostgreSQL local déjà démarré sur 127.0.0.1:5432
  exit /b 0
)

echo Démarrage de PostgreSQL local...
"%PGBIN%\pg_ctl.exe" start -D "%PGROOT%\pgdata" -l "%PGROOT%\postgres.log" -w -t 30
if errorlevel 1 (
  echo Échec du démarrage. Consultez "%PGROOT%\postgres.log".
  exit /b 1
)
echo PostgreSQL local démarré sur 127.0.0.1:5432
exit /b 0
