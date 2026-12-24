# Autorise le backend WinnerLife (port 3000) sur le réseau privé.
# À lancer dans PowerShell en tant qu'administrateur, ou via
# allow-backend-firewall.bat qui demande l'élévation automatiquement.

$ErrorActionPreference = 'Stop'
$ruleName = 'WinnerLife backend 3000'

$existing = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "La règle « $ruleName » existe déjà." -ForegroundColor Green
} else {
    New-NetFirewallRule `
        -DisplayName $ruleName `
        -Direction Inbound `
        -Protocol TCP `
        -LocalPort 3000 `
        -Action Allow `
        -Profile Private | Out-Null
    Write-Host "Règle « $ruleName » ajoutée (TCP 3000, réseau privé)." -ForegroundColor Green
}

$ip = (Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -like '192.168.*' -or $_.IPAddress -like '10.*' } |
    Select-Object -First 1).IPAddress
if ($ip) {
    Write-Host ""
    Write-Host "Depuis le téléphone, testez : http://${ip}:3000/api/health" -ForegroundColor Cyan
}
Read-Host "Appuyez sur Entrée pour fermer"
