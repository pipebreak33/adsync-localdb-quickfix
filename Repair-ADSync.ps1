<#
.SYNOPSIS
    Repairs an ADSync service that does not run because of a leftover SQL LocalDB process.
.DESCRIPTION
    Run elevated on the Entra Connect server. Does nothing if ADSync is already running.
    Each known cause is an entry in $Remedies (Name, Test, Fix). Add new ones there.
.PARAMETER WaitSeconds
    How long to wait for the service to reach Running.
.EXAMPLE
    .\Repair-ADSync.ps1 -WhatIf
.EXAMPLE
    .\Repair-ADSync.ps1 -WaitSeconds 180
.NOTES
    Author:  André
    Created: 2026-12-22
#>
#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [ValidateRange(30, 600)]
    [int]$WaitSeconds = 120
)

$ErrorActionPreference = 'Stop'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this script in an elevated PowerShell session.'
}
if (-not (Get-Service -Name ADSync -ErrorAction SilentlyContinue)) {
    throw "No ADSync service on $env:COMPUTERNAME. This is not the Entra Connect server."
}

function Get-LocalDbProcess {
    Get-CimInstance Win32_Process -Filter "Name='sqlservr.exe'" |
        Where-Object CommandLine -like '*\Instances\ADSync*'
}

function Export-ADSyncEvents {
    $events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2; StartTime = (Get-Date).AddDays(-7) } -ErrorAction SilentlyContinue |
        Where-Object ProviderName -match 'ADSync|Directory Synchronization|SQL' |
        Select-Object -First 100 TimeCreated, ProviderName, Id, Message
    if (-not $events) { return }
    # $PSScriptRoot is empty when the script is run straight from GitHub.
    $root = if ($PSScriptRoot) { $PSScriptRoot } else { Join-Path $HOME 'adsync-localdb-quickfix' }
    $dir = Join-Path $root 'export'
    New-Item -ItemType Directory -Path $dir -Force -WhatIf:$false | Out-Null
    $file = Join-Path $dir ('adsync-events-{0:yyyyMMdd-HHmmss}.csv' -f (Get-Date))
    $events | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8 -WhatIf:$false
    Write-Host "Events saved to $file"
}

# Add new causes here. Test returns $true when the cause is present, Fix repairs it.
$Remedies = @(
    @{
        Name = 'Leftover SQL LocalDB process'
        Test = { [bool](Get-LocalDbProcess) }
        Fix  = {
            foreach ($p in Get-LocalDbProcess) {
                # The process may exit on its own first. Warn and continue, the wait loop decides the outcome.
                try {
                    Stop-Process -Id $p.ProcessId -Force
                    Write-Host "Stopped sqlservr.exe PID $($p.ProcessId), started $($p.CreationDate)"
                } catch {
                    Write-Warning "Could not stop PID $($p.ProcessId): $($_.Exception.Message)"
                }
            }
        }
    }
)

$service = Get-Service -Name ADSync
if ($service.Status -eq 'Running') {
    Write-Host 'ADSync is already running. Nothing to repair.'
    return
}

Write-Host "ADSync status: $($service.Status)"
Export-ADSyncEvents

foreach ($remedy in $Remedies) {
    if (-not (& $remedy.Test)) {
        Write-Host "Not found: $($remedy.Name)"
        continue
    }
    Write-Host "Found: $($remedy.Name)"
    if ($PSCmdlet.ShouldProcess($env:COMPUTERNAME, "Fix: $($remedy.Name)")) {
        & $remedy.Fix
    }
}

if (-not $PSCmdlet.ShouldProcess('ADSync', 'Start service and run delta sync')) { return }

$deadline = (Get-Date).AddSeconds($WaitSeconds)
do {
    Start-Sleep -Seconds 10
    $service.Refresh()
    if ($service.Status -eq 'Stopped') {
        try { Start-Service -Name ADSync } catch { Write-Warning "Start failed: $($_.Exception.Message)" }
        $service.Refresh()
    }
} while ($service.Status -ne 'Running' -and (Get-Date) -lt $deadline)

if ($service.Status -ne 'Running') {
    throw "ADSync is still $($service.Status). Check the exported events and the troubleshooting section in README.md."
}

Import-Module ADSync
Start-ADSyncSyncCycle -PolicyType Delta
Get-ADSyncScheduler | Format-List SyncCycleEnabled, StagingModeEnabled, SyncCycleInProgress, NextSyncCycleStartTimeInUTC
