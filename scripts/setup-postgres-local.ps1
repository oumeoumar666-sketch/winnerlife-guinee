# PostgreSQL local WinnerLife (Windows)
#
# Installe une instance PostgreSQL autonome dans le profil de l'utilisateur,
# sans service Windows ni droits administrateur :
#   - programmes : %LOCALAPPDATA%\WinnerLife\pgsql
#   - données    : %LOCALAPPDATA%\WinnerLife\pgdata
#   - port       : 5432 (écoute uniquement sur 127.0.0.1)
#
# Le backend et les deux applications (joueur et gestion) partagent ensuite la
# même base via DATABASE_URL.

param(
    [string]$Version = "16.9-1",
    [string]$Superuser = "winnerlife",
    [string]$Password = "winnerlife_local",
    [string]$Database = "winnerlife"
)

$ErrorActionPreference = "Stop"
$root = Join-Path $env:LOCALAPPDATA "WinnerLife"
$zip = Join-Path $root "postgresql-$Version.zip"
$pgsql = Join-Path $root "pgsql"
$bin = Join-Path $pgsql "bin"
$data = Join-Path $root "pgdata"
$log = Join-Path $root "postgres.log"
$marker = Join-Path $root ".pgsql-extracted"

New-Item -ItemType Directory -Force -Path $root | Out-Null

# Le marqueur n'est écrit qu'après une extraction réussie : si le script a été
# interrompu (fermeture, timeout), les fichiers partiels sont jetés et
# l'extraction reprend depuis le ZIP déjà téléchargé.
$extracted = (Test-Path (Join-Path $bin "pg_ctl.exe")) -and
    (Test-Path $marker) -and
    ((Get-Content $marker -Raw -ErrorAction SilentlyContinue | Out-String).Trim() -eq $Version)

if (-not $extracted) {
    if (-not (Test-Path $zip)) {
        $url = "https://get.enterprisedb.com/postgresql/postgresql-$Version-windows-x64-binaries.zip"
        Write-Host "Téléchargement de PostgreSQL $Version..."
        curl.exe --fail --location --retry 3 --output $zip $url
        if ($LASTEXITCODE -ne 0) { throw "Téléchargement impossible : $url" }
    }

    Write-Host "Extraction des programmes PostgreSQL (patience, ~300 Mo)..."
    Remove-Item -Force $marker -ErrorAction SilentlyContinue
    if (Test-Path $pgsql) { Remove-Item -Recurse -Force $pgsql }
    tar.exe -xf $zip -C $root
    if ($LASTEXITCODE -ne 0) { throw "Extraction impossible : $zip" }
    Set-Content -Path $marker -Value $Version -Encoding ascii
}

if (-not (Test-Path (Join-Path $data "PG_VERSION"))) {
    Write-Host "Initialisation de la base dans $data..."
    New-Item -ItemType Directory -Force -Path $data | Out-Null
    $pwfile = Join-Path $root ".pg-init-password"
    try {
        Set-Content -Path $pwfile -Value $Password -Encoding ascii -NoNewline
        & (Join-Path $bin "initdb.exe") `
            -D $data `
            -U $Superuser `
            -A scram-sha-256 `
            --pwfile=$pwfile `
            --encoding=UTF8 `
            --locale=C
        if ($LASTEXITCODE -ne 0) { throw "initdb a échoué" }
    }
    finally {
        Remove-Item -Force $pwfile -ErrorAction SilentlyContinue
    }

    Add-Content -Path (Join-Path $data "postgresql.conf") -Value @"

# WinnerLife : instance locale uniquement.
listen_addresses = '127.0.0.1'
port = 5432
"@
}

$ready = & (Join-Path $bin "pg_isready.exe") -h 127.0.0.1 -p 5432 2>$null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Démarrage de PostgreSQL..."
    & (Join-Path $bin "pg_ctl.exe") start -D $data -l $log -w -t 30
    if ($LASTEXITCODE -ne 0) { throw "PostgreSQL n'a pas démarré. Voir $log" }
}

$env:PGPASSWORD = $Password
$exists = & (Join-Path $bin "psql.exe") `
    -h 127.0.0.1 -p 5432 -U $Superuser -d postgres `
    -tAc "select 1 from pg_database where datname = '$Database'"
if ($LASTEXITCODE -ne 0) { throw "Connexion PostgreSQL impossible" }

if ("$exists".Trim() -ne "1") {
    Write-Host "Création de la base $Database..."
    & (Join-Path $bin "createdb.exe") -h 127.0.0.1 -p 5432 -U $Superuser $Database
    if ($LASTEXITCODE -ne 0) { throw "Création de la base impossible" }
}

Write-Host ""
Write-Host "PostgreSQL local prêt." -ForegroundColor Green
Write-Host "Base      : $Database"
Write-Host "Utilisateur : $Superuser"
Write-Host "Adresse   : 127.0.0.1:5432"
Write-Host "Données   : $data"
Write-Host ""
Write-Host "DATABASE_URL=postgresql://${Superuser}:${Password}@127.0.0.1:5432/$Database"
