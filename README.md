**Svenska** | [English](README.en.md)

# ADSync fastnar i "Start Pending"

Snabbfix för Entra Connect när synken stannat och tjänsten `ADSync` inte kommer igång.

## Symptom

- Larm: *Synchronization has stopped for at least 24 hours*
- `Get-Service ADSync` visar `StartPending` (eller `Stopped`)
- `Get-ADSyncScheduler` svarar *Synchronization Service is not running*
- Application-loggen fylls med event 528 från `SQLLocalDB 15.0`: `CreateNamedPipeW returned error code: 5` (Access is denied)

## Orsak

Entra Connect använder som standard SQL LocalDB. En gammal `sqlservr.exe` för ADSync-instansen kan ligga kvar, och nya försök att starta LocalDB får då "Access denied".

Att den gamla processen blockerar den namngivna pipen är en tolkning av loggen. Att avsluta processen löste problemet. Varför den blev kvar är inte utrett.

## Kör direkt från GitHub

Kör i en upphöjd PowerShell på Entra Connect-servern. Testa först, inget stoppas eller startas:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/pipebreak33/adsync-localdb-quickfix/main/Repair-ADSync.ps1).TrimStart([char]0xFEFF))) -WhatIf
```

Kör sedan fixen:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/pipebreak33/adsync-localdb-quickfix/main/Repair-ADSync.ps1).TrimStart([char]0xFEFF)))
```

| Del | Vad | Varför |
|---|---|---|
| `irm` | Hämtar [Repair-ADSync.ps1](Repair-ADSync.ps1) från `main` | Inget behöver laddas ner för hand |
| `.TrimStart([char]0xFEFF)` | Tar bort filens BOM | Windows PowerShell 5.1 kan annars ge syntaxfel |
| `[scriptblock]::Create` och `&` | Kör skriptet i minnet | Parametrar som `-WhatIf` och `-WaitSeconds 180` fungerar |

Loggen sparas i `adsync-localdb-quickfix\export` i din profilmapp, även med `-WhatIf`. Läs skriptet innan du kör det, det körs med administratörsrättigheter.

Får du ett TLS-fel på en äldre server, kör det här först:

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
```

## Fel server?

Saknas tjänsten `ADSync` letar skriptet upp rätt server och avbryter utan att ändra något:

```text
No ADSync service on SERVER01. This is not the Entra Connect server. Run the script on: SERVER02 (ADSync is Running)
```

Namnet läses ur beskrivningen på kontona `MSOL_*` och `AAD_*` i den aktuella AD-domänen, som Entra Connect skapar vid installationen. Sedan kontrolleras tjänsten på servern via WinRM. Det kräver inga extra moduler och ingen inloggning mot Entra ID.

- Flera namn kan bero på en staging-server eller en gammal installation. Skriptet kan inte se vilken som är aktiv, kontrollera `StagingModeEnabled` i `Get-ADSyncScheduler`.
- Namnet kan saknas, till exempel om installationen använder ett eget konto eller om kontot finns i en annan domän.

## Oneliner utan nedladdning

När servern inte når GitHub. Den här varianten saknar `-WhatIf` och loggexport. Kör i en upphöjd PowerShell:

```powershell
if ((Get-Service ADSync).Status -ne 'Running') { Get-CimInstance Win32_Process -Filter "Name='sqlservr.exe'" | Where-Object CommandLine -like '*\Instances\ADSync*' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; Start-Sleep 60; if ((Get-Service ADSync).Status -eq 'Stopped') { Start-Service ADSync }; Start-ADSyncSyncCycle -PolicyType Delta }
```

| Del | Vad | Varför |
|---|---|---|
| `if (... -ne 'Running')` | Gör inget om tjänsten går | En frisk ADSync har också en `sqlservr.exe` |
| `Where-Object CommandLine -like ...` | Väljer bara ADSync-instansen | Andra SQL-instanser lämnas i fred |
| `Stop-Process -Force` | Avslutar den gamla processen | Så att LocalDB kan starta på nytt |
| `Start-Sleep 60` | Väntar | Tjänsten gör egna startförsök |
| `Start-Service` | Startar om den gett upp | Behövs bara vid `Stopped` |
| `Start-ADSyncSyncCycle` | Kör en deltasynk | Väntar inte på nästa schemalagda körning |

## Skriptet lokalt

Ladda ner repot och kör skriptet med kontroller, `-WhatIf` och export av loggen till `.\export`:

```powershell
.\Repair-ADSync.ps1 -WhatIf
.\Repair-ADSync.ps1
```

## Verifiera

```powershell
Connect-MgGraph -TenantId <tenant-id> -Scopes Organization.Read.All
Get-MgOrganization | Select-Object OnPremisesLastSyncDateTime   # UTC
```

## Om det är något annat

1. **Rätt server?** `Get-Service ADSync` ska hitta tjänsten. Skriptet föreslår annars rätt server. Kontot `Sync_<SERVERNAMN>_...` i Entra ID brukar peka ut servern.
2. **Tjänst och konto:** `Get-CimInstance Win32_Service -Filter "Name='ADSync'" | Format-List State, StartName, ProcessId`. Vid inloggningsfel, kontrollera att kontot inte är låst eller har bytt lösenord.
3. **Loggen:** Application-loggen, källorna `ADSync`, `Directory Synchronization` och `SQLLocalDB`.
4. **LocalDB:s egen logg:** `error.log` under `AppData\Local\Microsoft\Microsoft SQL Server Local DB\Instances\` i tjänstkontots profil.
5. **Korrupt model-databas:** se [Microsofts artikel](https://learn.microsoft.com/en-us/troubleshoot/azure/entra/entra-id/user-prov-sync/resolve-model-database-corruption-sqllocaldb).
6. **Full databas (10 GB):** se [Recover from LocalDB 10-GB limit](https://learn.microsoft.com/en-us/azure/active-directory/hybrid/tshoot-connect-recover-from-localdb-10gb-limit).
7. **Tjänsten går men synken fel:** kontrollera `Get-ADSyncScheduler` (`SyncCycleEnabled`, `StagingModeEnabled`) och Synchronization Service Manager.

## Lägga till ett steg

Lägg en post i `$Remedies` i `Repair-ADSync.ps1`:

```powershell
@{
    Name = 'Kort beskrivning av orsaken'
    Test = { <# returnera $true om problemet finns #> }
    Fix  = { <# åtgärda det #> }
}
```

`Test` får inte ändra något. `Fix` körs bakom `ShouldProcess`, så `-WhatIf` gäller automatiskt. Dokumentera symptomet i båda README-filerna.
