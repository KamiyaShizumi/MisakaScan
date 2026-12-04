param(
    [Parameter(Mandatory)] [string] $Installer,
    [Parameter(Mandatory)] [string] $Rollback,
    [Parameter(Mandatory)] [string] $InstallerSha256
)
$ErrorActionPreference = 'Stop'
$originalDigest = '63c54d7cc16ea62b159b35c807332c99d93914ce4d6ee6ea394812ffd42cb28d'
$originalUninstallerDigest = '7c88acb523c84ddafe91c07fa5820ccd4e1a9b2041d1a9d64e21e5e7138757f6'
$driverDigest = '523f5cc4549512a5a50b8453aac0d64b1e334af80a4a60488493d72c7cdb7373'
$uninstallKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\EPSON Scanner'
$uninstaller = 'C:\Program Files (x86)\epson\escndv\setup\setup.exe'
$original = Join-Path $Rollback 'V550_EScan_3924_AM.exe'
$driver = Join-Path $Rollback 'driver\eseb.inf'
$pnp = Join-Path $env:WINDIR 'System32\pnputil.exe'
$instance = 'USB\VID_04B8&PID_013B\a&38fb8e85&0&3'
$log = Join-Path $Rollback 'host-install.log'

function Write-Step([string] $Message) {
    ('{0:O} {1}' -f [datetimeoffset]::Now, $Message) | Add-Content -Encoding utf8 -LiteralPath $log
}
function Confirm-Hash([string] $Path, [string] $Expected) {
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash -ne $Expected) {
        throw "SHA-256 differs: $Path"
    }
}
function Invoke-Gui([string] $Path, [string] $Arguments) {
    $options = @{ FilePath=$Path; WorkingDirectory=(Split-Path -Parent $Path); Wait=$true; PassThru=$true }
    if ($Arguments) { $options.ArgumentList = $Arguments }
    (Start-Process @options).ExitCode
}
function Read-Scanner {
    (& $pnp /enum-devices /instanceid $instance /drivers) | Out-String
}
function Get-InstalledV550Driver {
    # PnPUtil localizes labels and can return success with no devices.
    $present = (& $pnp /enum-devices /instanceid $instance /connected) | Out-String
    if ($LASTEXITCODE -ne 0 -or $present -notmatch [regex]::Escape($instance)) { return }
    $device = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Enum\$instance" -ErrorAction SilentlyContinue
    if (!$device -or $device.Driver -notmatch '^\{6bdd1fc6-810f-11d0-bec7-08002be2092f\}\\\d{4}$') { return }
    $binding = Get-ItemProperty -LiteralPath ('HKLM:\SYSTEM\CurrentControlSet\Control\Class\' + $device.Driver) -ErrorAction SilentlyContinue
    if (!$binding -or $binding.InfPath -notmatch '^oem\d+\.inf$') { return }
    $digest = Get-FileHash -LiteralPath (Join-Path $env:WINDIR "INF\$($binding.InfPath)") -Algorithm SHA256 -ErrorAction SilentlyContinue
    if ($digest -and $digest.Hash -eq $driverDigest) { return $binding.InfPath }
}
function Confirm-DriverOwner {
    $states = (& $pnp /enum-devices) | Out-String
    if ($LASTEXITCODE -ne 0) { throw 'Windows could not enumerate driver bindings.' }
    $owners = ($states -split '(?m)(?=^Instance ID:)') |
        Where-Object { $_ -match '(?im)^Driver Name:\s+oem119\.inf\s*$' }
    if (@($owners).Count -gt 1 -or (@($owners).Count -eq 1 -and $owners -notmatch [regex]::Escape($instance))) {
        throw 'The V550 driver reports additional device bindings.'
    }
}
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Administrator authorization required.' }
$started = $false
try {
    Confirm-Hash $Installer $InstallerSha256
    Confirm-Hash $original $originalDigest
    Confirm-Hash $driver $driverDigest
    Confirm-Hash $uninstaller $originalUninstallerDigest
    $entry = Get-ItemProperty -LiteralPath $uninstallKey
    if ($entry.DisplayName -ne 'EPSON Scan' -or $entry.UninstallString -ne "$uninstaller /r") {
        throw 'The original Epson Scan uninstall entry changed.'
    }
    if ((Read-Scanner) -notmatch '(?i)oem119\.inf' -or
        (Get-Process -Name escndv,escfg,CaptureV550,TwainV550 -ErrorAction SilentlyContinue)) {
        throw 'The V550 configuration changed or a scan application is active.'
    }
    Confirm-Hash (Join-Path $env:WINDIR 'INF\oem119.inf') $driverDigest
    Confirm-DriverOwner
    Write-Step 'preflight-ok'
    $started = $true
    $code = Invoke-Gui $uninstaller '/r'
    Write-Step "epson-uninstaller exit $code"
    if ($code -ne 0 -or (Test-Path -LiteralPath $uninstallKey)) {
        throw 'The Epson uninstaller did not finish removing the original application.'
    }
    $oldInf = Join-Path $env:WINDIR 'INF\oem119.inf'
    if (Test-Path -LiteralPath $oldInf) {
        Confirm-Hash $oldInf $driverDigest
        Confirm-DriverOwner
        $removed = & $pnp /delete-driver oem119.inf /uninstall 2>&1
        $result = $LASTEXITCODE
        Write-Step ($removed | Out-String)
        if ($result -ne 0) { throw "V550 driver removal returned $result." }
    }
    Write-Step 'starting Misaka Scan Setup'
    $code = Invoke-Gui $Installer ''
    Write-Step "misaka-installer exit $code"
    if ($code -ne 0 -and $code -ne 3010) { throw "Misaka Scan installer returned $code." }
    if ($code -eq 3010) {
        Write-Step 'restart-required'
        exit 3010
    }
    $deadline = [datetime]::UtcNow.AddSeconds(45)
    do {
        $binding = Get-InstalledV550Driver
        if ($binding) { break }
        Start-Sleep -Seconds 1
    } while ([datetime]::UtcNow -lt $deadline)
    Write-Step (Read-Scanner)
    if (!$binding) {
        throw 'The V550 did not reconnect with its verified OEM driver within 45 seconds.'
    }
    Write-Step "installation-complete (V550 bound to $binding)"
    exit 0
}
catch {
    Write-Step $_.Exception.Message
    if ($started -and -not (Test-Path -LiteralPath $uninstallKey) -and
        -not (Test-Path -LiteralPath (Join-Path $env:WINDIR 'twain_32\escndv\MisakaScanTools'))) {
        Write-Step 'attempting original V550 recovery'
        $recover = & $pnp /add-driver $driver /install 2>&1
        Write-Step ($recover | Out-String)
        $code = Invoke-Gui $original ''
        Write-Step "original-installer exit $code"
    }
    exit 1
}
