# Avaya one-X Communicator – zero-touch account provisioning (logon script / scheduled task)

Configure **Avaya one-X Communicator 6.2.x** (H.323 or SIP softphone) for the logged-on user **without the GUI**:
extension from Active Directory, station password, protocol, server list, dialing rules, video on/off, no
first-run wizard, optional auto-login – and optionally start the softphone. Built for a helpdesk that runs
one-X on non-persistent Citrix VDI, works just as well on physical PCs and with GPO logon scripts.

Everything is based on reverse-engineering the product's own storage (Process Monitor, its logs, the .NET UI
assemblies and the native engine DLL) – see [`REVERSE-ENGINEERING-NOTES.md`](REVERSE-ENGINEERING-NOTES.md) for the
full walkthrough with all commands and the little tools in [`tools/`](tools).

> Tested with one-X Communicator 6.2.14.2 (SP14 Patch 1, merged engine GA-2.2.0.183) on Windows 11 / Windows
> PowerShell 5.1. No RSAT, no AD module, no admin rights needed for the per-user part.

---

## 1. Where one-X Communicator stores the account

| Setting | Location | Details |
|---|---|---|
| **Extension + password** | **Windows Credential Manager** (per user) | Generic credential `TargetName = "Avaya one-X Communicator \| Sip"` (this one target is used for **both H.323 and SIP**). `UserName` = extension (engine parameter `SipUserAccount`). Blob = password as **UTF‑16LE + one extra 0x00 byte** (size = 2·len+1). `Persist` = 3 (Enterprise). Written/read by the engine (`CWinCredentialAdaptor::WriteCredential/ReadCredential` → `CredWriteW/CredReadW`) at start-up → the login window is pre-filled. |
| **Server list** | `%APPDATA%\Avaya\Avaya one-X Communicator\config.xml` | H.323: parameter `SipProxyServerList` (comma separated – yes, the H.323 gatekeeper list lives in a parameter called *SipProxyServerList*; the UI does `IsSIP ? SipControllerList : SipProxyServerList`). SIP: `SipControllerList` + `SipDomain`. |
| **Protocol** | `config.xml` `SignalProtocol`; `onexcuiconfig.xml` `<Application><SignalProtocol>`; `InstallConfig.xml` `<SignalProtocol>` (install dir, admin default) | **0 = SIP, 1 = H.323** everywhere (`etSignalProtocol`). The installer may write `2` into InstallConfig.xml – the UI treats anything but 0/1 as "not set" (→ SIP unless the user file says otherwise). |
| **Setup wizard** | `onexcuiconfig.xml` `<RunWizard>`; machine-wide `InstallConfig.xml` `<BypassSetupWizard>true</BypassSetupWizard>` | Wizard shows once when `RunWizard=true` (default for a new profile) unless BypassSetupWizard is set. |
| **Auto-login** | `onexcuiconfig.xml` `<Application><AutoLogin>` | = Preferences ▸ "Automatically login if possible when application restarts". |
| **Enable Video Calls** | `config.xml` `UserEnableVideo` (1/0); machine-wide `InstallConfig.xml` `<EnableVideo>` | `EnableVideo=false` removes the checkbox and starts the engine with `/enablevideo=0`. |
| **Dialing Rules** | `config.xml` | `DialPlanOutsideLineAccessCode`, `DialPlanCountryCode`, `DialPlanAreaCode`, `DialPlanPBXPrefix`, `DialPlanLongDistanceAccessCode`, `DialPlanInternationalAccessCode`, `DialPlanExtensionLengthList`, `DialPlanNationalPhoneNumbLengthList`, `UserEnableDialingRules` (1/0), `ConfirmDialStringEnabled` (1/0), `DialPlanLocalCallPrefix` (= area code when "Include area/city code for local calls" is ticked, else empty). |
| Start with Windows | `HKCU\…\CurrentVersion\Run` | = Preferences ▸ "Run … when I log on to Windows" (not managed here – keep it off when the task starts the app). |
| Other credential slots | Credential Manager `Avaya one-X Communicator \| Portal`, `\| InstantMsg`, `\| EWS`, `\| MM`, `\| BackupServer`, `\| Dot1x`, `\| Wml`, `\| PrevSip`, `\| SipUser`, `\| Admin` | one-X Portal / IM / Exchange etc. – not needed for basic telephony. |

Not used for the account: `HKLM\SOFTWARE\WOW6432Node\Avaya\Avaya one-X Communicator\Settings` (install path,
data path, log settings only) and `HKCU\Software\Avaya`.

## 2. `Set-OneXCommunicatorAccount.ps1`

Windows PowerShell 5.1 compatible, ADSI only (binds to the user's own AD object by SID – readable by any domain
user), never prints the password, logs to `%LOCALAPPDATA%\Avaya-oneX-logon.log`.

1. Extension ← `-Extension` or the current user's AD attribute (`-AdAttribute`, default `extensionAttribute11`;
   empty = nothing to do, exit 0).
2. Password ← `-Password <fixed>` | `-PasswordAdAttribute <attr>` | `-PasswordSameAsExtension` | your own scheme in
   `Get-DerivedStationPassword` (hook; refuses by default so nobody gets a silently wrong code).
3. Aborts if `onexcui.exe` is running (`-StopRunningApp [-RestartApp]` or `-IgnoreRunningApp` to override) – the
   app re-saves its in-memory values on exit.
4. Writes the Credential Manager entry exactly like the engine (`advapi32!CredWriteW`, see §1).
5. Patches/creates `config.xml`: `SignalProtocol`, `SipProxyServerList` **or** `SipControllerList`+`SipDomain`,
   `UserEnableVideo` (off unless `-EnableVideoCalls`), Dialing Rules (`-CountryCode`, `-AreaCode`,
   `-OutsideLineAccessCode`, `-ExtensionLength`, `-NationalNumberLength`, … / `-SkipDialingRules`).
6. Patches `onexcuiconfig.xml` (`SignalProtocol`, `RunWizard=false` unless `-Wizard Keep`, `AutoLogin On|Off`), or
   – for a brand-new profile – creates it from an embedded template (the file the UI itself generates) so the first
   start is wizard-free and already in the right protocol.
7. Optional machine defaults (elevated; `-SetMachineDefaults` / `-MachineDefaultsOnly`): `InstallConfig.xml`
   `SignalProtocol`, `BypassSetupWizard=true`, `EnableVideo` (original kept as `InstallConfig.xml.orig`).
8. `-StartApp` launches the softphone when done.
9. A calm on-screen pop-up ("Please wait a few seconds…" → "Your phone extension is ready" → closes when the
   softphone shows its window; grey "could not configure" note on failure). Texts are parameters (`-Message*`),
   `-MessageRightToLeft` for RTL languages, `-NoMessage` for silence, `-DemoMessage` to preview.

On/off options are **switches** (`-StartApp`, `-NoMessage`, `-EnableVideoCalls`, `-DisableDialingRules`,
`-IncludeAreaCodeForLocalCalls`, `-ConfirmBeforeDialing`, `-PasswordSameAsExtension`, …) because
`powershell.exe -File` – how Task Scheduler runs scripts – cannot pass `$true/$false` values.

```powershell
# test PC without AD
.\Set-OneXCommunicatorAccount.ps1 -Extension 1234 -PasswordSameAsExtension -ServerList 192.0.2.10

# GPO logon script (User Configuration ▸ Windows Settings ▸ Scripts ▸ Logon ▸ PowerShell)
Set-OneXCommunicatorAccount.ps1 -ServerList 192.0.2.10 -Password 123456 -CountryCode 44 -AreaCode 20 -AutoLogin On -StartApp

# SIP
Set-OneXCommunicatorAccount.ps1 -Protocol SIP -ServerList sm1.example.com -SipDomain example.com -PasswordAdAttribute extensionAttribute12
```
Exit codes: 0 ok / nothing to do, 1 error, 2 app running.

## 3. Deployment without GPO – Scheduled Task (Citrix master image, VDI, PCs)

`Install-OneXLogonTask.ps1` (run once, **elevated**; a Citrix master image passes the task on to every VDA):

```powershell
.\Install-OneXLogonTask.ps1 -TaskArguments '-ServerList 192.0.2.10 -Password 123456 -CountryCode 44 -AreaCode 20 -AutoLogin On -StartApp'
.\Install-OneXLogonTask.ps1 -Uninstall
```
* copies the script to `C:\Program Files\Avaya-oneX-LogonScript\` (users read/execute only);
* registers `\Avaya\one-X Communicator - configure account at logon`: trigger **At log on – any user** (20 s
  delay), principal **group `BUILTIN\Users`** ("run only when user is logged on") → runs **in the logging-on user's
  own session and identity** (Credential Manager, `%APPDATA%`, AD self-read), RunLevel Limited, multiple instances
  in parallel (shared session hosts), 10‑min limit, hidden window;
* applies the machine defaults (`-SkipMachineDefaults` to skip).

Notes: non-persistent VDI needs no profile roaming – the task rebuilds everything at every logon. Keep the app's
own "Run when I log on to Windows" off (`-StartApp` starts it). Standard users cannot start the task manually
(only the trigger / an admin can). Troubleshooting: `%LOCALAPPDATA%\Avaya-oneX-logon.log`,
`wevtutil sl Microsoft-Windows-TaskScheduler/Operational /e:true`.

## 4. Quick manual checks
```powershell
cmdkey /list | findstr /i "one-X"
Get-Content "$env:APPDATA\Avaya\Avaya one-X Communicator\config.xml"
Select-String -Path "$env:APPDATA\Avaya\Avaya one-X Communicator\onexcuiconfig.xml" -Pattern 'SignalProtocol|RunWizard|AutoLogin'
```

## 5. Disclaimer
Not affiliated with Avaya. Uses only public Win32 APIs and the product's documented file locations; verified on
one version – other versions may differ. Use at your own risk.
