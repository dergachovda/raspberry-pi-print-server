<#
.SYNOPSIS
    Adds the Raspberry Pi CUPS Raw print queue on Windows for fast PDF printing.

.DESCRIPTION
    Connects Windows to the CUPS raw queue (HPLaserJetM15a_Raw by default) over IPP
    using the local HP LaserJet M14-M17 PCLmS driver. This renders PDFs on the Windows PC
    and streams raw bytes through the Pi Zero W to USB, avoiding multi-minute Pi CPU delays.

.EXAMPLE
    .\scripts\add-windows-printer.ps1 -PiHost 192.168.68.109
.EXAMPLE
    .\scripts\add-windows-printer.ps1 -PiHost 192.168.68.109 -SetDefault
.EXAMPLE
    .\scripts\add-windows-printer.ps1 -PiHost 192.168.68.109 -UseHttps -SetDefault
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PiHost,

    [string]$QueueName = "HPLaserJetM15a_Raw",

    [string]$PrinterName = "HPLaserJetM15a Raw (Pi)",

    [string]$DriverName = "HP LaserJet M14-M17 PCLmS",

    [switch]$UseHttps,

    [switch]$SetDefault,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scheme = if ($UseHttps) { "https" } else { "http" }
$portUrl = "${scheme}://${PiHost}:631/printers/${QueueName}"

Write-Host "==========================================" -ForegroundColor Cyan
Write-Host "  Add Windows Network Printer (CUPS Raw)" -ForegroundColor Cyan
Write-Host "  Printer: $PrinterName" -ForegroundColor Cyan
Write-Host "  URL:     $portUrl" -ForegroundColor Cyan
Write-Host "  Driver:  $DriverName" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan

# 1. Verify CUPS queue is reachable
Write-Host "[1/4] Checking CUPS queue at $portUrl ..." -ForegroundColor Yellow
try {
    $resp = Invoke-WebRequest -Uri $portUrl -UseBasicParsing -TimeoutSec 10
    if ($resp.StatusCode -ne 200) {
        throw "Unexpected HTTP status $($resp.StatusCode)"
    }
    Write-Host "      Queue is reachable (HTTP 200)." -ForegroundColor Green
} catch {
    throw "Could not reach CUPS queue at $portUrl. Ensure the Pi is online and '$QueueName' exists (run setup.sh on the Pi). Details: $_"
}

# 2. Verify printer driver is installed on Windows (auto-matches both "PCLmS" and "PCLm-S")
Write-Host "[2/4] Checking Windows printer driver '$DriverName'..." -ForegroundColor Yellow
$driver = Get-PrinterDriver -Name $DriverName -ErrorAction SilentlyContinue
if (-not $driver) {
    $driver = Get-PrinterDriver -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*M14-M17*PCLm*" } | Select-Object -First 1
    if ($driver) {
        $DriverName = $driver.Name
    }
}
if (-not $driver) {
    Write-Host "ERROR: Driver '$DriverName' is not installed on this PC." -ForegroundColor Red
    $hpDrivers = Get-PrinterDriver -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*HP*" -or $_.Name -like "*LaserJet*" }
    if ($hpDrivers) {
        Write-Host "Available HP drivers on this PC:" -ForegroundColor Yellow
        $hpDrivers | ForEach-Object { Write-Host "  - $($_.Name)" }
        Write-Host "Re-run with -DriverName '<name>' or install the HP LaserJet M14-M17 PCLmS / PCLm-S driver from hp.com." -ForegroundColor Yellow
    } else {
        Write-Host "Install the HP LaserJet M14-M17 PCLmS / PCLm-S driver (or connect the printer once via USB to auto-install it), then re-run." -ForegroundColor Yellow
    }
    exit 1
}
Write-Host "      Driver found: $($driver.Name)" -ForegroundColor Green

# 3. Check if printer already exists
$existing = Get-Printer -Name $PrinterName -ErrorAction SilentlyContinue
if ($existing) {
    if ($Force) {
        Write-Host "[3/4] Removing existing printer '$PrinterName' (-Force)..." -ForegroundColor Yellow
        Remove-Printer -Name $PrinterName
    } else {
        Write-Host "[3/4] Printer '$PrinterName' already exists (Port: $($existing.PortName)). Use -Force to recreate." -ForegroundColor Yellow
        if ($SetDefault) {
            $wmi = Get-CimInstance -ClassName Win32_Printer -Filter "Name='$($PrinterName -replace "'", "''")'"
            if ($wmi) {
                Invoke-CimMethod -InputObject $wmi -MethodName SetDefaultPrinter | Out-Null
                Write-Host "      Set '$PrinterName' as default printer." -ForegroundColor Green
            }
        }
        exit 0
    }
}

# 4. Install printer via Windows printui.dll (creates a native IPP port automatically)
Write-Host "[3/4] Adding printer '$PrinterName' via Windows IPP..." -ForegroundColor Yellow
$argsList = @(
    "printui.dll,PrintUIEntry",
    "/if",
    "/u",
    "/b", "`"$PrinterName`"",
    "/r", "`"$portUrl`"",
    "/m", "`"$DriverName`""
)
if ($SetDefault) {
    $argsList += "/y"
}

$proc = Start-Process -FilePath "rundll32.exe" -ArgumentList $argsList -Wait -PassThru
if ($proc.ExitCode -ne 0) {
    throw "rundll32 PrintUIEntry failed with exit code $($proc.ExitCode). Try running PowerShell as Administrator."
}

# 5. Verify installation
Write-Host "[4/4] Verifying installed printer..." -ForegroundColor Yellow
$installed = Get-Printer -Name $PrinterName -ErrorAction SilentlyContinue
if (-not $installed) {
    throw "Printer '$PrinterName' was not found after installation. Try running PowerShell as Administrator or add manually via Settings -> Printers."
}

$installed | Select-Object Name, DriverName, PortName, PrinterStatus | Format-Table -AutoSize
Write-Host "Done! '$PrinterName' is ready for fast PDF printing." -ForegroundColor Green
