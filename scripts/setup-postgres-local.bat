@echo off
rem Installe et initialise PostgreSQL local WinnerLife (sans droits admin).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup-postgres-local.ps1"
pause
