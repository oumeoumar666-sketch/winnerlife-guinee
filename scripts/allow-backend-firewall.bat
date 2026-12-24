@echo off
rem Demande l'élévation Windows puis autorise le port 3000 pour le backend local.
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','%~dp0allow-backend-firewall.ps1'"
