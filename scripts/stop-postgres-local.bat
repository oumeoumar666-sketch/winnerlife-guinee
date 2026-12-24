@echo off
rem Arrête PostgreSQL local WinnerLife.
setlocal
set "PGROOT=%LOCALAPPDATA%\WinnerLife"
set "PGBIN=%PGROOT%\pgsql\bin"

if not exist "%PGBIN%\pg_ctl.exe" (
  echo PostgreSQL local introuvable.
  exit /b 1
)

"%PGBIN%\pg_isready.exe" -h 127.0.0.1 -p 5432 >nul 2>&1
if not %errorlevel%==0 (
  echo PostgreSQL local n'est pas démarré.
  exit /b 0
)

"%PGBIN%\pg_ctl.exe" stop -D "%PGROOT%\pgdata" -m fast -w
