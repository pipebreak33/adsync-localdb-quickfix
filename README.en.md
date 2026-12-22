[Svenska](README.md) | **English**

# ADSync stuck in "Start Pending"

Quick fix for Entra Connect when sync has stopped and the `ADSync` service does not start.

## Symptoms

- Alert: *Synchronization has stopped for at least 24 hours*
- `Get-Service ADSync` shows `StartPending` (or `Stopped`)
- `Get-ADSyncScheduler` returns *Synchronization Service is not running*
- The Application log fills up with event 528 from `SQLLocalDB 15.0`: `CreateNamedPipeW returned error code: 5` (Access is denied)

## Cause

Entra Connect uses SQL LocalDB by default. An old `sqlservr.exe` for the ADSync instance can be left running, and new attempts to start LocalDB then fail with "Access denied".

That the old process blocks the named pipe is an interpretation of the log. Ending the process solved the problem. Why it was left running has not been investigated.

## Run straight from GitHub

Run in an elevated PowerShell on the Entra Connect server. Test first, nothing is stopped or started:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/pipebreak33/adsync-localdb-quickfix/main/Repair-ADSync.ps1).TrimStart([char]0xFEFF))) -WhatIf
```

Then run the fix:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/pipebreak33/adsync-localdb-quickfix/main/Repair-ADSync.ps1).TrimStart([char]0xFEFF)))
```

| Part | What | Why |
|---|---|---|
| `irm` | Fetches [Repair-ADSync.ps1](Repair-ADSync.ps1) from `main` | No manual download needed |
| `.TrimStart([char]0xFEFF)` | Removes the file's BOM | Windows PowerShell 5.1 may otherwise report a syntax error |
| `[scriptblock]::Create` and `&` | Runs the script in memory | Parameters such as `-WhatIf` and `-WaitSeconds 180` work |

The log is saved to `adsync-localdb-quickfix\export` in your profile folder, even with `-WhatIf`. Read the script before you run it, it runs with administrator rights.

If you get a TLS error on an older server, run this first:

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
```

## Wrong server?

If the `ADSync` service is missing, the script looks up the right server and stops without changing anything:

```text
No ADSync service on SERVER01. This is not the Entra Connect server. Run the script on: SERVER02 (ADSync is Running)
```

The name is read from the description of the `MSOL_*` and `AAD_*` accounts in the current AD domain, which Entra Connect creates during installation. The service on that server is then checked over WinRM. This needs no extra modules and no sign-in to Entra ID.

- Several names can mean a staging server or an old installation. The script cannot tell which one is active, check `StagingModeEnabled` in `Get-ADSyncScheduler`.
- The name can be missing, for example if the installation uses a custom account or the account is in another domain.

## One-liner without download

For when the server cannot reach GitHub. This variant has no `-WhatIf` and no log export. Run in an elevated PowerShell:

```powershell
if ((Get-Service ADSync).Status -ne 'Running') { Get-CimInstance Win32_Process -Filter "Name='sqlservr.exe'" | Where-Object CommandLine -like '*\Instances\ADSync*' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; Start-Sleep 60; if ((Get-Service ADSync).Status -eq 'Stopped') { Start-Service ADSync }; Start-ADSyncSyncCycle -PolicyType Delta }
```

| Part | What | Why |
|---|---|---|
| `if (... -ne 'Running')` | Does nothing if the service is running | A healthy ADSync also has a `sqlservr.exe` |
| `Where-Object CommandLine -like ...` | Selects only the ADSync instance | Other SQL instances are left alone |
| `Stop-Process -Force` | Ends the old process | So that LocalDB can start again |
| `Start-Sleep 60` | Waits | The service makes its own start attempts |
| `Start-Service` | Starts it if it has given up | Only needed when `Stopped` |
| `Start-ADSyncSyncCycle` | Runs a delta sync | Does not wait for the next scheduled run |

## Run the script locally

Download the repo and run the script with checks, `-WhatIf` and log export to `.\export`:

```powershell
.\Repair-ADSync.ps1 -WhatIf
.\Repair-ADSync.ps1
```

## Verify

```powershell
Connect-MgGraph -TenantId <tenant-id> -Scopes Organization.Read.All
Get-MgOrganization | Select-Object OnPremisesLastSyncDateTime   # UTC
```

## If it is something else

1. **Right server?** `Get-Service ADSync` should find the service. Otherwise the script suggests the right server. The account `Sync_<SERVERNAME>_...` in Entra ID usually points to the server.
2. **Service and account:** `Get-CimInstance Win32_Service -Filter "Name='ADSync'" | Format-List State, StartName, ProcessId`. For logon errors, check that the account is not locked and that its password has not changed.
3. **The log:** the Application log, sources `ADSync`, `Directory Synchronization` and `SQLLocalDB`.
4. **LocalDB's own log:** `error.log` under `AppData\Local\Microsoft\Microsoft SQL Server Local DB\Instances\` in the service account's profile.
5. **Corrupt model database:** see [Microsoft's article](https://learn.microsoft.com/en-us/troubleshoot/azure/entra/entra-id/user-prov-sync/resolve-model-database-corruption-sqllocaldb).
6. **Full database (10 GB):** see [Recover from LocalDB 10-GB limit](https://learn.microsoft.com/en-us/azure/active-directory/hybrid/tshoot-connect-recover-from-localdb-10gb-limit).
7. **The service runs but sync fails:** check `Get-ADSyncScheduler` (`SyncCycleEnabled`, `StagingModeEnabled`) and Synchronization Service Manager.

## Adding a step

Add an entry to `$Remedies` in `Repair-ADSync.ps1`:

```powershell
@{
    Name = 'Short description of the cause'
    Test = { <# return $true if the problem exists #> }
    Fix  = { <# fix it #> }
}
```

`Test` must not change anything. `Fix` runs behind `ShouldProcess`, so `-WhatIf` applies automatically. Document the symptom in both README files.
