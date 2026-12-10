[CmdletBinding()]
param(
    [switch]$SkipAutostart,
    [switch]$OnlyTask,
    [switch]$CleanupLegacy
)

$ErrorActionPreference = 'Stop'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$exe = Join-Path $dir 'KuroHUD.exe'

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Register-KuroHudTask {
    param([string]$TargetExe, [string]$WorkDir)
    $taskName = 'KuroHUD'
    # Clean up old TrofeoLCD task name if present
    Unregister-ScheduledTask -TaskName 'TrofeoLCD' -Confirm:$false -ErrorAction SilentlyContinue

    $action = New-ScheduledTaskAction -Execute $TargetExe -WorkingDirectory $WorkDir
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $trigger.Delay = 'PT6S'
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) `
        -ExecutionTimeLimit ([TimeSpan]::Zero)
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest

    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger `
        -Settings $settings -Principal $principal `
        -Description 'Starts native KuroHUD.exe elevated at logon (Thermalright Trofeo WinUSB + Lovingcool AIO Serial).' | Out-Null
    Write-Host "  - Autostart task '$taskName' -> $TargetExe (Elevated, at logon)" -ForegroundColor Green

    if ($CleanupLegacy) {
        Get-Process -Name 'trofeo_lcd_core' -ErrorAction SilentlyContinue | ForEach-Object { try { $_.CloseMainWindow() | Out-Null } catch {} }
        Start-Sleep -Milliseconds 900
        Get-Process -Name 'KuroHUD', 'trofeo_lcd', 'trofeo_lcd_core', 'lovingcool_lcd' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 1200

        # Remove legacy trofeo_lcd wrapper files from KuroHUD directory
        foreach ($legacyFile in @('trofeo_lcd.exe', 'trofeo_lcd_core.exe', 'trofeo_config.exe', 'trofeo.conf', 'launcher.log', 'lovingcool_status.txt')) {
            $lf = Join-Path $WorkDir $legacyFile
            if (Test-Path -LiteralPath $lf) { Remove-Item -Force -LiteralPath $lf -ErrorAction SilentlyContinue }
        }
        foreach ($legacyDir in @('layouts', 'profiles')) {
            $ld = Join-Path $WorkDir $legacyDir
            if (Test-Path -LiteralPath $ld) { Remove-Item -Recurse -Force -LiteralPath $ld -ErrorAction SilentlyContinue }
        }

        $roots = @((Join-Path $env:USERPROFILE 'Documents'), ([Environment]::GetFolderPath('MyDocuments'))) | Select-Object -Unique
        foreach ($r in $roots) {
            foreach ($old in @('ThermalRight Screen', 'Lovingcool Screen', 'KuroBeat', 'ytm-remote')) {
                $p = Join-Path $r $old
                if (Test-Path -LiteralPath $p) {
                    Remove-Item -Recurse -Force -LiteralPath $p -ErrorAction SilentlyContinue
                    Write-Host "  - Removed legacy folder $p" -ForegroundColor Yellow
                }
            }
        }
        Start-ScheduledTask -TaskName $taskName
        Write-Host "  - Started native KuroHUD from $TargetExe" -ForegroundColor Green
    } else {
        Start-ScheduledTask -TaskName $taskName
        Write-Host "  - Started native KuroHUD from $TargetExe" -ForegroundColor Green
    }
}

if ($OnlyTask) {
    if (-not (Test-Path -LiteralPath $exe)) { throw "Missing $exe" }
    Register-KuroHudTask -TargetExe $exe -WorkDir $dir
    exit 0
}

Write-Host "Installing native KuroHUD from $dir ..." -ForegroundColor Cyan

# If old KuroHUD/trofeo_lcd is running, stop gracefully before building new binary when elevated
if (Test-IsAdmin) {
    Get-Process -Name 'trofeo_lcd_core' -ErrorAction SilentlyContinue | ForEach-Object { try { $_.CloseMainWindow() | Out-Null } catch {} }
    Start-Sleep -Milliseconds 700
    Get-Process -Name 'KuroHUD', 'trofeo_lcd', 'trofeo_lcd_core' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 600
}

& (Join-Path $dir 'build.ps1')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$startDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Kuro'
New-Item -ItemType Directory -Path $startDir -Force | Out-Null
$wsh = New-Object -ComObject WScript.Shell
$sc = $wsh.CreateShortcut((Join-Path $startDir 'KuroHUD.lnk'))
$sc.TargetPath = $exe
$sc.Arguments = '--ui'
$sc.WorkingDirectory = $dir
$sc.IconLocation = "$exe,0"
$sc.Description = 'KuroHUD - Native Dual-Display Hardware Monitor & Visualizer'
$sc.Save()

Write-Host ""
Write-Host "KuroHUD installed!" -ForegroundColor Green
Write-Host "  - Exe:            $exe"
Write-Host "  - Shortcut:       $(Join-Path $startDir 'KuroHUD.lnk')"

if (-not $SkipAutostart) {
    if (Test-IsAdmin) {
        Register-KuroHudTask -TargetExe $exe -WorkDir $dir
    } else {
        Write-Host "  - Requesting UAC elevation to register elevated startup task 'KuroHUD'..." -ForegroundColor Yellow
        $extra = if ($CleanupLegacy) { ' -CleanupLegacy' } else { '' }
        $psArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`" -OnlyTask$extra"
        try {
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $psArgs -Verb RunAs -Wait -PassThru
            if ($p.ExitCode -eq 0) {
                Write-Host "  - Autostart task 'KuroHUD' registered!" -ForegroundColor Green
            } else {
                Write-Warning "Autostart task registration returned exit code $($p.ExitCode)."
            }
        } catch {
            Write-Warning "Skipped elevated startup task registration (UAC declined or unavailable). Run install.ps1 as Administrator later."
        }
    }
}
