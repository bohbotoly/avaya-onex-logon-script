# How the Avaya one-X Communicator account storage was reverse-engineered

Every command below was actually run on the DEV PC (Windows 11, one-X Communicator 6.2.14.2 SP14 Patch1,
merged engine GA-2.2.0.183). Nothing here needed a decompiler, a debugger, admin rights or internet access –
only Sysinternals Process Monitor for the initial discovery, PowerShell 7 (for the .NET metadata tricks; everything
else also works in 5.1) and the product's own logs. The helper scripts referenced as `tools\…` are in the `tools`
folder next to this file.

---

## 0. How it started – Process Monitor

The first and decisive observation was made with **Sysinternals Process Monitor** before any scripting:
with ProcMon running, the extension and password were entered once in the one-X GUI (Settings ▸ Telephony / the
setup wizard) and saved. The trace showed that at that exact moment

* `onexcui.exe` rewrote `%APPDATA%\Avaya\Avaya one-X Communicator\config.xml` (which afterwards contained the
  server list – but **no** extension and **no** password), and
* a file was created/updated under **`%APPDATA%\Microsoft\Credentials\<GUID>`** – the on-disk store of the
  **Windows Credential Manager** (the write is performed by `lsass.exe` on behalf of the application, so it only
  shows up when the ProcMon filter is not restricted to `onexcui.exe`, or when watching that path).

Conclusion from ProcMon: *extension + password are written into Windows Credential Manager, everything else into
config.xml*. Everything below is the follow-up work to turn that finding into a script: which credential entry
exactly, its layout, which engine parameters the GUI fields correspond to, how the protocol/wizard logic works,
and how to reproduce all writes without the GUI.

## 0b. Method in one paragraph

1. Start from the ProcMon finding (Credential Manager + `config.xml`) and the product's *own* trail: install dir,
   per-user data dir, registry, **its logs**.
2. Change something through the GUI once and watch **what the logs say the GUI sent to the engine**
   (the UI and the native engine talk XML over a local socket and log every message) – this names the parameters.
3. Identify the exact Credential Manager entry and its byte layout with the Win32 credential API.
4. Confirm by looking **inside the binaries**: strings + imports in the native DLL, metadata + IL of the .NET UI.
5. Reproduce the writes with your own code, then **let the application prove it** (start it, look at the screen).

---

## 1. What is installed?

The working directory was the Start Menu folder, so the first step was resolving the shortcuts:

```powershell
Get-ChildItem -Recurse -Force "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Avaya"

$sh = New-Object -ComObject WScript.Shell
Get-ChildItem -Recurse -Filter *.lnk "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Avaya" |
  ForEach-Object { $l = $sh.CreateShortcut($_.FullName); [PSCustomObject]@{ Name=$_.Name; Target=$l.TargetPath; WorkDir=$l.WorkingDirectory } }
```
→ MSI advertised shortcut, working dir `C:\Program Files (x86)\Avaya\Avaya one-X Communicator\`.

```powershell
Get-ChildItem -Force "C:\Program Files (x86)\Avaya\Avaya one-X Communicator\"
(Get-Item "C:\Program Files (x86)\Avaya\Avaya one-X Communicator\onexcui.exe").VersionInfo | Format-List ProductName, ProductVersion
```
→ `onexcui.exe` (.NET/WPF UI), `Avaya.UCA.SparkManager.dll` (.NET API layer), `AvayaFlareEngineDLL.dll` (27 MB native
engine), `InstallConfig.xml`, `login.xml`. Version 6.2.14.2.

Admin files in the install dir:
```powershell
Get-Content "C:\Program Files (x86)\Avaya\Avaya one-X Communicator\InstallConfig.xml"   # CitrixMode, EnableVideo, SignalProtocol=2 ...
Get-Content "C:\Program Files (x86)\Avaya\Avaya one-X Communicator\login.xml"           # AllowMyComputerLogin
```

## 2. Per-user data, registry, credential store

```powershell
foreach ($p in "$env:APPDATA\Avaya", "$env:LOCALAPPDATA\Avaya", "$env:ProgramData\Avaya") {
  "=== $p ==="; if (Test-Path $p) { Get-ChildItem -Recurse -Force $p | Select-Object FullName, Length, LastWriteTime }
}
```
→ `%APPDATA%\Avaya\Avaya one-X Communicator\` with `config.xml`, `config_backup.xml`, `onexcuiconfig.xml`,
`userprofile.xml`, `dirserver.xml`, `addresses.xml`, `Log Files\`. Read them all:

```powershell
$d = "$env:APPDATA\Avaya\Avaya one-X Communicator"
Get-Content "$d\config.xml"          # <ConfigData xmlns="http://xml.avaya.com/endpointAPI"><parameter><name>..</name><value>..</value>
Get-Content "$d\onexcuiconfig.xml"   # <UserData><Application><SignalProtocol>1</SignalProtocol><RunWizard>..<AutoLogin>..
Get-Content "$d\dirserver.xml"; Get-Content "$d\userprofile.xml"
```
Observation (matching the ProcMon trace): `config.xml` had the server (`SipProxyServerList`) but **no extension
and no password**.

Registry (checked to rule it out completely):
```powershell
foreach ($root in 'HKCU:\Software\Avaya','HKLM:\SOFTWARE\Avaya','HKLM:\SOFTWARE\WOW6432Node\Avaya') { Get-ChildItem -Recurse $root | % Name }
Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Avaya\Avaya one-X Communicator\Settings'   # InstallPath, DataPathExtension, log settings only
Get-ChildItem HKCU:\Software -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'onex|one-X|Avaya' } | % Name
```
→ nothing account-related.

Credential Manager – ProcMon had shown *that* the store is used; the next step was to find *which entry*:
```powershell
cmdkey /list | Select-String -Pattern 'Avaya|Target'
```
→ **`LegacyGeneric:target=Avaya one-X Communicator | Sip`** – the entry written at the moment the GUI saved the
account. (`cmdkey /list:<name>` chokes on the `|`, so the details were read through the Win32 API – see §4.)

## 3. The logs are the Rosetta stone (parameter names)

ProcMon told us *where* the values go; the logs told us *what they are called* inside the product.
`Log Files\onexcapi.txt` logs every XML message between UI and engine. Two things were gold:

*The complete parameter catalogue* – the UI's first `GetSettingsRequest` lists every setting name:
```powershell
Select-String -Path "$d\Log Files\onexcapi.txt" -Pattern '<data>' | Select-Object -First 200
```
(`SignalProtocol, SipUserAccount, SipUserPassword, SipProxyServerList, SipControllerList, SipDomain, DialPlan*,
UserEnableVideo, ...`)

*What the wizard wrote* – after the account had been entered once in the GUI, the log shows the exact request:
```powershell
Select-String -Path "$d\Log Files\onexcapi.txt" -Pattern 'SetSettingsRequest' -Context 0,30
```
```xml
<SetSettingsRequest ...>
  <data><name>SipUserAccount</name><value><stringValue>1234</stringValue></value></data>
  <data><name>SipUserPassword</name><value><stringValue>********</stringValue></value></data>
  <data><name>BlockEmergencyCall</name><value><boolValue>true</boolValue></value></data>
  <data><name>SipProxyServerList</name><value><stringValue>192.0.2.10</stringValue></value></data>
</SetSettingsRequest>
<ConfigurationUpdatedEvent><type>DataUserCredentials</type><param>414</param></ConfigurationUpdatedEvent>   <!-- 414 = SipUserAccount, 417 = SipUserPassword -->
```
So the GUI "Extension / Password / Server list" = engine parameters `SipUserAccount` / `SipUserPassword` /
`SipProxyServerList` – and the credentials are a special type (`DataUserCredentials`) that never appears in `config.xml`.

`Log Files\EndpointLog.txt` (native engine) dumps the whole parameter table with current values at start-up –
handy for defaults and names:
```powershell
Select-String -Path "$d\Log Files\EndpointLog.txt" -Pattern '^\[[0-9a-f]+\]\s+(SignalProtocol|SipUserAccount|SipProxyServerList|SipControllerList|DialPlan\S*|UserEnableVideo|EnableVideo)\s+='
Select-String -Path "$d\Log Files\EndpointLog.txt" -Pattern 'UpdateMasterTable|Save\(\)|WriteCredential|ReadCredential'
```
(`Config::CConfigurationManager::UpdateMasterTable name SipUserAccount[ -> 1234]`, `Save()` = writes config.xml.)

## 4. Reading the credential the way the app does (CredRead) – metadata only

The Credential Manager files ProcMon pointed at (`%APPDATA%\Microsoft\Credentials\<GUID>`) are DPAPI-encrypted, so
they are not inspected directly; instead the entry is read through the same Win32 API the application uses.
`tools\Get-OneXCredentialInfo.ps1` (P/Invoke `advapi32!CredReadW`, prints target/type/persist/username/blob size,
never the secret):
```powershell
.\tools\Get-OneXCredentialInfo.ps1
```
```
TargetName : Avaya one-X Communicator | Sip
Type       : 1 (GENERIC)      Persist : 3 (ENTERPRISE)
UserName   : 1234             BlobSize: 13 bytes   (blob does NOT look like plain UTF-16: odd length)
```
`tools\Test-OneXCredentialBlobShape.ps1` counts byte classes without printing them:
```
len=13 printableASCII=6 digits=6 letters=0 NUL=7 nonPrintable=0
```
6 digits + 7 NUL bytes in 13 bytes ⇒ a 6-character password stored as **UTF‑16LE (12 bytes) plus one extra 0x00**
(size = 2·len + 1). The app later confirmed the interpretation: its login window showed 6 password dots, and a
credential we wrote with 8 chars (17 bytes) showed 8 dots.

The core of the reader (C# via `Add-Type`):
```csharp
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
public struct CREDENTIAL { public uint Flags; public uint Type; public string TargetName; public string Comment;
  public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten; public uint CredentialBlobSize; public IntPtr CredentialBlob;
  public uint Persist; public uint AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName; }
[DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredRead(string target, uint type, uint flags, out IntPtr cred);
[DllImport("advapi32.dll", SetLastError = true)] static extern void CredFree(IntPtr cred);
// CredRead("Avaya one-X Communicator | Sip", 1 /*GENERIC*/, 0, out p); Marshal.PtrToStructure(p, typeof(CREDENTIAL)); Marshal.Copy(blob...) ; CredFree(p);
```

## 5. Confirming it in the native engine (strings + imports)

No IDA needed – plain string mining of `AvayaFlareEngineDLL.dll` for both ASCII and UTF‑16 strings:
```powershell
$f = "C:\Program Files (x86)\Avaya\Avaya one-X Communicator\AvayaFlareEngineDLL.dll"
$bytes = [IO.File]::ReadAllBytes($f)
$ascii = [Text.Encoding]::ASCII.GetString($bytes); $uni = [Text.Encoding]::Unicode.GetString($bytes)
foreach ($pat in 'CredWrite','CredRead','one-X Communicator \|','CryptProtectData') {
  "{0,-25} ascii={1} unicode={2}" -f $pat, ([regex]::Matches($ascii,$pat)).Count, ([regex]::Matches($uni,$pat)).Count }
# neighbours of the target-name template (all credential "slots"):
$idx = $uni.IndexOf("Avaya one-X Communicator | ")
[regex]::Matches($uni.Substring($idx-1500, 3000), '[\x20-\x7E]{2,}') | % Value
```
→ imports `CredWriteW` / `CredReadW` from ADVAPI32, class `CWinCredentialAdaptor::WriteCredential/ReadCredential`
(`"%ls Credentials for target %ls could not write with err %d"`), template `"Avaya one-X Communicator | "` followed by
the suffix list `Sip, SipUser, PrevSip, Portal, InstantMsg, MM, EWS, NonPersistentEWS, Dot1x, Wml, BackupServer, Admin`.

## 6. Reading the .NET UI without a decompiler

`onexcui.exe` and `Avaya.UCA.SparkManager.dll` are managed assemblies. Three home-made tools using
`System.Reflection.Metadata` (ships with PowerShell 7):

**a) all string literals + all types/methods/fields/properties**
```powershell
.\tools\Dump-DotNetStringsAndMembers.ps1 -Path "C:\Program Files (x86)\Avaya\Avaya one-X Communicator\onexcui.exe" -OutDir .\out
.\tools\Dump-DotNetStringsAndMembers.ps1 -Path "C:\Program Files (x86)\Avaya\Avaya one-X Communicator\Avaya.UCA.SparkManager.dll" -OutDir .\out
Select-String .\out\*.members.txt -Pattern 'SipUserAccount|AlternateGK|UserControlSettingsPhoneViewModel|DialingRules|EnableVideo'
Select-String .\out\*.userstrings.txt -Pattern 'H323|SignalProtocol|installConfigProtocol|1XCSIP'
```
(How it walks the `#US` heap: `MetadataTokens.UserStringHandle(1)` → `MetadataReader.GetUserString()` →
`MetadataReaderExtensions.GetNextHandle()` until the heap size from `GetHeapSize(HeapIndex.UserString)`.)

**b) enum values** (constants table) – e.g. the protocol numbering:
```powershell
# etSignalProtocol: eSIGNALPROTOCOL_UNDEFINED=-1, eSIP=0, eH323=1
foreach ($th in $md.TypeDefinitions) { $t=$md.GetTypeDefinition($th); if ($md.GetString($t.Name) -eq 'etSignalProtocol') {
  foreach ($fh in $t.GetFields()) { $f=$md.GetFieldDefinition($fh); $c=$f.GetDefaultValue(); if (-not $c.IsNil) { $br=$md.GetBlobReader($md.GetConstant($c).Value); "$($md.GetString($f.Name)) = $($br.ReadInt32())" } } } }
```

**c) call graph of a method** (`Dump-DotNetCallGraph.ps1`: walks the IL bytes, prints `call/callvirt/newobj` targets,
`ldstr` literals, `ldfld/stfld`, branches) – this is what mapped GUI fields to engine parameters:
```powershell
.\tools\Dump-DotNetCallGraph.ps1 -Path ...\onexcui.exe -TypeRegex 'UserControlSettingsPhoneViewModel$' -MethodRegex '^(set_Extension|set_Password|ReadControllerList|WriteControllerList|get_EnableVideo|set_EnableVideo)$'
.\tools\Dump-DotNetCallGraph.ps1 -Path ...\onexcui.exe -TypeRegex 'UserControlSettingsDialingRules$' -MethodRegex '^(UpdateSettings|SaveSettings)$'
.\tools\Dump-DotNetCallGraph.ps1 -Path ...\onexcui.exe -TypeRegex 'UserControlWizardTelephonyViewModel$' -MethodRegex '^(SaveSettings|WriteControllerList)$'
```
Findings (all later confirmed on screen):
* `set_Extension` → `Configuration.SipUserAccount`, `set_Password` → `Configuration.SipUserPassword`
* `ReadControllerList/WriteControllerList` → `IsSIP ? SipControllerList : SipProxyServerList` (branch direction read from
  `brfalse/brtrue` – ternaries compile "false branch first", if/else "true branch first")
* `IsSIP ↔ SignalProtocol==0`, `IsH323 ↔ SignalProtocol==1`; wizard `SaveSettings` calls `SaveEmergencyCallHandlingSetting`
  only for H.323 (that is why `BlockEmergencyCall` appeared in the log) and stores the choice in `AppData.SignalProtocol`
* Video checkbox: `get/set_EnableVideo` → `Configuration.UserEnableVideo`; visibility ← `Configuration.EnableVideo` (InstallConfig)
* Dialing Rules page: text boxes → `DialPlanOutsideLineAccessCode, DialPlanCountryCode, DialPlanAreaCode, DialPlanPBXPrefix,
  DialPlanLongDistanceAccessCode, DialPlanInternationalAccessCode, DialPlanExtensionLengthList, DialPlanNationalPhoneNumbLengthList`;
  check boxes → `UserEnableDialingRules`, `ConfirmDialStringEnabled`; "Include area code" → `DialPlanLocalCallPrefix = area code | ""`
* `Configuration.get_SipUserAccount` = engine setting id **414**, `SipUserPassword` = **417**, `SignalProtocol` = 488
  (matches the `ConfigurationUpdatedEvent` params in the log)

**d) full IL disassembly** (`Disasm-DotNetIL.ps1`, opcode table taken from `System.Reflection.Emit.OpCodes`) for the
few methods where branch logic mattered:
```powershell
.\tools\Disasm-DotNetIL.ps1 -Path ...\onexcui.exe -TypeRegex 'SparkDll$' -MethodRegex '^Start$'                    # protocol selection + "/signalprotocol=" engine arg
.\tools\Disasm-DotNetIL.ps1 -Path ...\onexcui.exe -TypeRegex 'WindowLaunchPad$' -MethodRegex '^InitialStartup$'   # when the wizard runs, BypassSetupWizard
.\tools\Disasm-DotNetIL.ps1 -Path ...\Avaya.UCA.SparkManager.dll -TypeRegex '\.Configuration$' -MethodRegex '^AreRequiredLoginSettingsConfigured$'
```
Decoded logic:
* `proto = (AllowSignalProtocolChange && user∈{0,1}) ? user : (install∈{0,1} ? install : SIP)`; engine started with
  `/disableautologin /xmlport=N /reghklmpath=... /signalprotocol=<proto> /enablevideo=<InstallConfig.EnableVideo>`
* wizard shown iff `RunWizard` (default true on a fresh profile) and not `InstallConfig.BypassSetupWizard`
* required for login: H.323 → `SipProxyServerList`; SIP → `SipControllerList` + `SipDomain`

`AdminConfig::Initialize` also revealed the full admin file set (`discover.xml, login.xml, customize.xml,
installconfig.xml, featureButtonLabels.xml`, read from install dir and data dir) and `InstallConfigData::Load` showed
`SignalProtocol` is a plain `Int32` (so the installer's `2` is loaded and then ignored as "not 0/1").

## 7. Writing the account ourselves

**Credential** – identical layout to the engine (from `Set-OneXCommunicatorAccount.ps1`, class `OneXCred`):
```csharp
[DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredWrite(ref CREDENTIAL cred, uint flags);
public static int Write(string target, string userName, string password, uint persist) {
    byte[] utf16 = Encoding.Unicode.GetBytes(password);          // UTF-16LE
    byte[] blob  = new byte[utf16.Length + 1];                    // + one extra 0x00  -> size = 2*len+1
    Buffer.BlockCopy(utf16, 0, blob, 0, utf16.Length);
    CREDENTIAL c = new CREDENTIAL();
    c.Type = 1;                                                    // CRED_TYPE_GENERIC
    c.TargetName = "Avaya one-X Communicator | Sip";
    c.UserName = userName;                                         // the extension
    c.Persist = persist;                                           // 3 = ENTERPRISE (what the app uses), fallback 2
    c.CredentialBlobSize = (uint)blob.Length; c.CredentialBlob = Marshal.AllocHGlobal(blob.Length);
    Marshal.Copy(blob, 0, c.CredentialBlob, blob.Length);
    bool ok = CredWrite(ref c, 0); Marshal.FreeHGlobal(c.CredentialBlob); return ok ? 0 : Marshal.GetLastWin32Error();
}
```
PowerShell side: `[OneXCred]::Write('Avaya one-X Communicator | Sip', $Extension, $Password, 3)`.

**config.xml** – XmlDocument with the `http://xml.avaya.com/endpointAPI` namespace, `PreserveWhitespace = $true`,
add/patch `<parameter><name>X</name><value>Y</value></parameter>`, save with `XmlWriterSettings` UTF‑8 *without* BOM,
CRLF, no XML declaration (exactly how the engine writes it; the engine re-saves only non-default values on exit).

**onexcuiconfig.xml** – patch `<Application><SignalProtocol|RunWizard|AutoLogin>` if the file exists; for a fresh profile
seed it from a template = the file the UI itself generated (XmlSerializer output), placeholders filled.

**InstallConfig.xml** (machine, admin): `SignalProtocol=1`, `BypassSetupWizard=true`, `EnableVideo=false`.

## 8. Letting the application prove it

Every claim was closed by starting one-X and looking: login window pre-filled (extension + dot count = password length),
Settings ▸ Telephony (protocol, server, video checkbox present/absent), Settings ▸ Dialing Rules, and a "first logon"
simulation (profile files moved away, script run, app started: no wizard). The engine log confirmed the credential is
read at start-up (`SipUserAccount = 1234` in the parameter table although config.xml has no such parameter).

## 9. Task Scheduler facts learned on the way

* A task with **principal = group `BUILTIN\Users`** + trigger *At log on (any user)* runs in the logging-on user's own
  session and token (verified: `user=<PC>\<user>` in the user log). Standard users cannot start it manually – only the
  trigger (or an admin) can.
* `powershell.exe -File` **cannot pass `$true/$false` to `[bool]` parameters** (all of `$false`, `:$false`, `0`, `false`
  fail) → on/off options must be `[switch]`es.
* `Process.MainWindowHandle` stays 0 for one-X (its windows are *owned* dialogs) → detect its visible window with
  `EnumWindows` + `IsWindowVisible` + `GetWindowThreadProcessId`.
* Gotcha: a shell running inside a packaged (MSIX) app sees a virtualised `%LOCALAPPDATA%`
  (`Packages\<app>\LocalCache\Local`) – reading `\\localhost\c$\Users\…` bypasses that when checking what a task
  really wrote.

## 10. Toolbox (folder `tools`)

| Script | Purpose |
|---|---|
| `Get-OneXCredentialInfo.ps1` | CredRead metadata of `Avaya one-X Communicator \| Sip` (no secret) |
| `Test-OneXCredentialBlobShape.ps1` | byte-class statistics of the blob (proved UTF-16LE + NUL) |
| `Test-PasswordAgainstStoredCredential.ps1` | compares a given password with the stored blob – prints only true/false (handy to validate a derivation scheme) |
| `Backup-Restore-OneXCredential.ps1` | `-Mode Backup/Restore` of the credential to a DPAPI-protected file (used around tests) |
| `Dump-DotNetStringsAndMembers.ps1` | user-string heap + type/member list of a .NET assembly |
| `Dump-DotNetCallGraph.ps1` | per-method call/ldstr/field/branch listing (poor-man's decompiler) |
| `Disasm-DotNetIL.ps1` | full IL disassembly of selected methods |
