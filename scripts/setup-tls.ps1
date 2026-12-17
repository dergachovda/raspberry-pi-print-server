<#
.SYNOPSIS
    Generates a locally trusted HTTPS certificate with mkcert on Windows and installs it into CUPS on the Raspberry Pi.

.DESCRIPTION
    1. Installs mkcert via winget if not already present.
    2. Installs the mkcert local Root CA into the Windows Trusted Root Certification Authorities store.
    3. Generates a TLS certificate valid for the Pi IP, printserver.local, and printserver.
    4. Uploads the certificate/key to the Pi via scp and installs them into /etc/cups/ssl/ with proper permissions.
    5. Verifies trusted HTTPS against the Windows certificate store.

.EXAMPLE
    .\scripts\setup-tls.ps1 -PiHost 192.168.68.109
.EXAMPLE
    .\scripts\setup-tls.ps1 -PiHost 192.168.68.109 -PiUser pi -Hostname printserver
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PiHost,

    [string]$PiUser = "pi",

    [string]$Hostname = "printserver",

    [string]$CertDir = (Join-Path $env:USERPROFILE ".certs\printserver"),

    [switch]$SkipDeploy
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-Mkcert {
    $cmd = Get-Command mkcert -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    $wingetPkg = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (Test-Path $wingetPkg) {
        $found = Get-ChildItem -Path $wingetPkg -Filter "mkcert*.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

Write-Host "==========================================" -ForegroundColor Cyan
Write-Host "  CUPS Trusted HTTPS Setup (mkcert)" -ForegroundColor Cyan
Write-Host "  Target: $PiUser@$PiHost ($Hostname)" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan

# 1. Ensure mkcert is installed
$mkcert = Resolve-Mkcert
if (-not $mkcert) {
    Write-Host "[1/5] Installing mkcert via winget..." -ForegroundColor Yellow
    winget install --id FiloSottile.mkcert --accept-source-agreements --accept-package-agreements
    $mkcert = Resolve-Mkcert
    if (-not $mkcert) {
        throw "mkcert installation succeeded but mkcert.exe could not be located. Restart your terminal and re-run."
    }
}
Write-Host "[1/5] Using mkcert: $mkcert" -ForegroundColor Green

# 2. Install local Root CA into Windows trust store
Write-Host "[2/5] Installing local Root CA into Windows trust store..." -ForegroundColor Yellow
& $mkcert -install
if ($LASTEXITCODE -ne 0) { throw "mkcert -install failed (exit $LASTEXITCODE)" }

# 3. Generate certificate and private key (stored outside repo)
New-Item -ItemType Directory -Path $CertDir -Force | Out-Null
$certFile = Join-Path $CertDir "$Hostname.crt"
$keyFile  = Join-Path $CertDir "$Hostname.key"

$sanList = @($PiHost, "$Hostname.local", $Hostname) | Select-Object -Unique
Write-Host "[3/5] Generating certificate for: $($sanList -join ', ')" -ForegroundColor Yellow
& $mkcert -cert-file $certFile -key-file $keyFile @sanList
if ($LASTEXITCODE -ne 0) { throw "mkcert cert generation failed (exit $LASTEXITCODE)" }
Write-Host "      Cert: $certFile" -ForegroundColor Green
Write-Host "      Key:  $keyFile" -ForegroundColor Green

if ($SkipDeploy) {
    Write-Host "[SKIP] -SkipDeploy specified. Copy $certFile and $keyFile to the Pi and run sudo bash ~/setup.sh." -ForegroundColor Yellow
    exit 0
}

# 4. Upload and install on the Pi
$remote = "$PiUser@$PiHost"
Write-Host "[4/5] Uploading certificate and key to $remote..." -ForegroundColor Yellow
scp -O $certFile $keyFile "${remote}:~/"
if ($LASTEXITCODE -ne 0) { throw "scp upload failed (exit $LASTEXITCODE)" }

Write-Host "      Installing into /etc/cups/ssl/ and restarting CUPS (sudo password may be prompted)..." -ForegroundColor Yellow
$remoteCmd = @"
set -e
sudo mkdir -p /etc/cups/ssl
TS=`$(date +%Y%m%d%H%M%S)
for f in /etc/cups/ssl/*.crt /etc/cups/ssl/*.key; do
  [ -e "`$f" ] && [ ! -L "`$f" ] && sudo cp -a "`$f" "`${f}.bak.`$TS" || true
done
sudo install -o root -g lp -m 644 ~/$Hostname.crt /etc/cups/ssl/$Hostname.crt
sudo install -o root -g lp -m 640 ~/$Hostname.key /etc/cups/ssl/$Hostname.key
sudo ln -sf /etc/cups/ssl/$Hostname.crt /etc/cups/ssl/$PiHost.crt
sudo ln -sf /etc/cups/ssl/$Hostname.key /etc/cups/ssl/$PiHost.key
sudo ln -sf /etc/cups/ssl/$Hostname.crt /etc/cups/ssl/$Hostname.local.crt
sudo ln -sf /etc/cups/ssl/$Hostname.key /etc/cups/ssl/$Hostname.local.key
rm -f ~/$Hostname.key
sudo cupsd -t
sudo systemctl restart cups
if systemctl is-active --quiet print-server-dashboard 2>/dev/null; then
  sudo systemctl restart print-server-dashboard
fi
"@ -replace "`r`n", "`n"

ssh -t $remote $remoteCmd
if ($LASTEXITCODE -ne 0) { throw "Remote certificate install failed (exit $LASTEXITCODE)" }

# 5. Verify trusted HTTPS from Windows
Write-Host "[5/5] Verifying trusted HTTPS on https://${PiHost}:631/admin ..." -ForegroundColor Yellow
Start-Sleep -Seconds 2
$resp = Invoke-WebRequest -Uri "https://${PiHost}:631/" -UseBasicParsing
Write-Host "      Verified! HTTP $($resp.StatusCode) — TLS certificate is trusted by Windows." -ForegroundColor Green
Write-Host ""
Write-Host "Done! Open https://${PiHost}:631/admin in your browser." -ForegroundColor Cyan
Write-Host "Note: If Chrome was already open, navigate to chrome://restart so it reloads the Windows trust store." -ForegroundColor DarkGray
