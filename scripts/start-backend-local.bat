@echo off
rem Backend local WinnerLife avec PostgreSQL persistant.
rem La base et les comptes survivent aux redémarrages du backend.
cd /d "%~dp0..\backend"
set PORT=3000
set ADMIN_TOKEN=admin-test
if not defined DATABASE_URL set DATABASE_URL=postgresql://winnerlife:winnerlife_local@127.0.0.1:5432/winnerlife
if not defined ORANGE_MERCHANT_NUMBER set ORANGE_MERCHANT_NUMBER=625339916
if not defined KYC_REQUIRED set KYC_REQUIRED=1
title WinnerLife backend local - PostgreSQL - port 3000
call "%~dp0start-postgres-local.bat"
if errorlevel 1 (
  echo.
  echo La base PostgreSQL locale n'a pas demarre.
  echo Lancez scripts\setup-postgres-local.bat une premiere fois.
  pause
  exit /b 1
)
if not defined SMS_DEV_MODE set SMS_DEV_MODE=1
if not defined SMS_LOGIN_ENABLED set SMS_LOGIN_ENABLED=0
if not defined EMAIL_DEV_MODE set EMAIL_DEV_MODE=1
if exist ".env" (
  echo Fichier backend\.env charge.
  node --env-file=.env server.js
) else (
  echo Aucun fichier backend\.env : mode de developpement.
  node server.js
)
pause
