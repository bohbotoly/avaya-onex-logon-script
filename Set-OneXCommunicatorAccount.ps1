<#
.SYNOPSIS
    Logon script - configures the Avaya one-X Communicator (6.2.x) telephony account of the CURRENT USER
    (extension, station password, protocol, server list) from Active Directory, without touching the GUI.

.DESCRIPTION
    Where one-X Communicator 6.2.14 (merged engine 2.2) keeps these settings (verified by reverse engineering
    onexcui.exe / Avaya.UCA.SparkManager.dll / AvayaFlareEngineDLL.dll and by testing on a live install):

      Extension + password   Windows Credential Manager, GENERIC credential
                             TargetName = "Avaya one-X Communicator | Sip"    (used for BOTH H.323 and SIP)
                             UserName   = extension           (engine parameter SipUserAccount)
                             Blob       = password as UTF-16LE + one extra 0x00 byte  (size = 2*len+1)
                             Persist    = 3 (ENTERPRISE)      (engine parameter SipUserPassword)
                             The engine (CWinCredentialAdaptor) reads it with CredReadW at start-up.

      Server list            %APPDATA%\Avaya\Avaya one-X Communicator\config.xml
                             H.323 : <parameter> SipProxyServerList  = "ip1,ip2"     (yes, that name is used for H.323)
                             SIP   : <parameter> SipControllerList   = "ip1,ip2"  + SipDomain

      Protocol               config.xml <parameter> SignalProtocol   0 = SIP, 1 = H.323
                             onexcuiconfig.xml <Application><SignalProtocol>   (same numbering, user's choice)
                             InstallConfig.xml (install dir) <SignalProtocol>   (admin default for new users)

      Wizard / auto-login    onexcuiconfig.xml <Application><RunWizard> / <AutoLogin>
                             machine-wide: InstallConfig.xml <BypassSetupWizard>true</BypassSetupWizard>

    The script never displays the password. Run it in the user's context (GPO "Logon script"), BEFORE
    one-X Communicator is started (the app caches the values in memory and re-saves them on exit).

.PARAMETER Extension
    Extension to configure. If omitted, it is read from the current user's AD attribute (-AdAttribute,
    default extensionAttribute11). Use this on machines without AD (dev/test).

.PARAMETER Password / PasswordAdAttribute / PasswordSameAsExtension
    Where the station security code (password) comes from - one of them is required:
      -Password <fixed>              same code for everybody
      -PasswordAdAttribute <attr>    read it from another AD attribute of the user
      -PasswordSameAsExtension       code = extension
    Or implement your own scheme in Get-DerivedStationPassword (used when none of the above is given).

.PARAMETER ServerList
    H.323 gatekeeper / CLAN addresses (or SIP controllers when -Protocol SIP). Written comma separated.

.PARAMETER OutsideLineAccessCode / CountryCode / AreaCode / PbxPrefix / LongDistanceAccessCode /
           InternationalAccessCode / ExtensionLength / NationalNumberLength
    Settings ▸ Dialing Rules values. Defaults = one-X Communicator's own defaults (9 / 1 / - / - / 1 / 011 / 5 / 10);
    pass your country's values. Always written (use -SkipDialingRules to leave the user's dialing rules alone).

.PARAMETER DisableDialingRules / IncludeAreaCodeForLocalCalls / ConfirmBeforeDialing
    Dialing Rules check boxes, as switches: default = "Apply dialing rules" ON, the other two OFF.
    (Switches, not [bool]: Task Scheduler / powershell.exe -File cannot pass $true/$false to a script.)

.PARAMETER NoMessage / MessageRightToLeft / Message*
    A calm on-screen pop-up is shown by default while the script works ("please wait a few seconds..."), then a
    short "done" or "could not configure" note; all texts are parameters (any language; -MessageRightToLeft for
    RTL languages such as Hebrew/Arabic - keep the file UTF-8 with BOM if you put non-ASCII defaults in it).
    -NoMessage runs silently; -DemoMessage previews the pop-up and exits without changing anything.

.PARAMETER Protocol
    H323 (default) or SIP.

.PARAMETER SipDomain
    Required for -Protocol SIP.

.PARAMETER AutoLogin
    Keep (default) / On / Off  -> "Automatically login if possible when application restarts".

.PARAMETER Wizard
    Off (default): RunWizard=false in onexcuiconfig.xml -> the first-run "setup wizard" is not shown (everything
    is pre-configured by this script).  Keep: leave the wizard flag alone.

.PARAMETER EnableVideoCalls
    Switch. Settings ▸ Telephony ▸ "Enable Video Calls" (engine parameter UserEnableVideo). Absent (default) =
    unchecked at every logon. With -SetMachineDefaults/-MachineDefaultsOnly the same value also goes to
    InstallConfig.xml <EnableVideo> (false = the option disappears and video is off machine-wide).

.PARAMETER SetMachineDefaults / MachineDefaultsOnly
    (needs admin rights) Write InstallConfig.xml in the install directory: SignalProtocol (0/1) for new users,
    BypassSetupWizard=true, EnableVideo (see -EnableVideoCalls). The original file is kept once as
    InstallConfig.xml.orig. -MachineDefaultsOnly does just that and exits (use it on the master image; the
    installer Install-OneXLogonTask.ps1 calls it for you). Optional for the per-user part - the script already
    seeds a complete onexcuiconfig.xml for new profiles.

.PARAMETER StopRunningApp / RestartApp / IgnoreRunningApp / StartApp
    If onexcui.exe is running the script aborts (values would be overwritten by the app on exit) unless
    -StopRunningApp (kill it; -RestartApp starts it again when done) or -IgnoreRunningApp (write anyway, values
    apply at next start) is given. -StartApp launches one-X Communicator at the end if it is not running - use it
    when the script is the thing that starts the softphone at logon (VDI / scheduled task).

.NOTES
    New profile (user never started the app): the script creates %APPDATA%\Avaya\Avaya one-X Communicator\
    with a minimal config.xml and a complete onexcuiconfig.xml (template = the file the app itself generates,
    with SignalProtocol / RunWizard / AutoLogin patched). Existing profile: only the relevant values are patched.

.EXAMPLE
    # GPO logon script (domain): extension from extensionAttribute11, fixed station code, H.323 gatekeeper
    # 192.0.2.10, country code 44 / area 20, auto-login
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File \\domain\netlogon\Set-OneXCommunicatorAccount.ps1 -ServerList 192.0.2.10 -Password 123456 -CountryCode 44 -AreaCode 20 -AutoLogin On

.EXAMPLE
    # test PC without AD
    .\Set-OneXCommunicatorAccount.ps1 -Extension 1234 -PasswordSameAsExtension -ServerList 192.0.2.10
#>
[CmdletBinding()]
param(
    [string]$Extension,
    [string]$AdAttribute = 'extensionAttribute11',
    [string]$Password,
    [string]$PasswordAdAttribute,
    [switch]$PasswordSameAsExtension,
    [string[]]$ServerList,
    [ValidateSet('H323', 'SIP')][string]$Protocol = 'H323',
    [string]$SipDomain,
    [ValidateSet('Keep', 'On', 'Off')][string]$AutoLogin = 'Keep',
    [ValidateSet('Off', 'Keep')][string]$Wizard = 'Off',
    # --- Settings > Dialing Rules (defaults = the product's own defaults; pass your country's values) ---
    [string]$OutsideLineAccessCode = '9',
    [string]$CountryCode = '1',
    [string]$AreaCode = '',
    [string]$PbxPrefix = '',
    [string]$LongDistanceAccessCode = '1',
    [string]$InternationalAccessCode = '011',
    [string]$ExtensionLength = '5',            # comma separated list allowed, e.g. '4,5'
    [string]$NationalNumberLength = '10',      # comma separated list allowed, e.g. '9,10'
    # NOTE: on/off options are SWITCHES (present = on) because Task Scheduler / powershell.exe -File cannot pass
    #       [bool] values ($true/$false/0/1 all fail to bind in -File mode).
    [switch]$DisableDialingRules,              # unticks "Apply dialing rules for outgoing calls" (default: ticked)
    [switch]$IncludeAreaCodeForLocalCalls,     # ticks "Include area/city code when making a local call" (default: off)
    [switch]$ConfirmBeforeDialing,             # ticks "Display confirmation window before dialing a number" (default: off)
    [switch]$SkipDialingRules,                 # do not touch the dialing rules at all
    # --- Settings > Telephony > "Enable Video Calls" (engine parameter UserEnableVideo) ---
    [switch]$EnableVideoCalls,                 # default: video OFF (and hidden machine-wide by the machine defaults)
    # --- misc ---
    [switch]$SetMachineDefaults,
    [switch]$MachineDefaultsOnly,              # only write InstallConfig.xml (elevated, e.g. on the master image) and exit
    [switch]$StopRunningApp,
    [switch]$RestartApp,
    [switch]$IgnoreRunningApp,                 # write anyway while the app runs (picked up at next start; the app may overwrite on exit)
    [switch]$StartApp,                         # start one-X Communicator when done (if it is not running) - handy for VDI logon tasks
    [int]$AdRetries = 4,                       # AD lookup retries (logon timing on VDI)
    [int]$AdRetryDelaySeconds = 5,
    # --- calm on-screen message while working (small pop-up, no buttons, closes by itself) ---
    [switch]$NoMessage,                        # run silently (message is ON by default)
    [switch]$MessageRightToLeft,               # RTL layout for Hebrew / Arabic texts
    [string]$MessageTitle     = 'Please wait a few seconds...',
    [string]$MessageBody      = '',            # default depends on -StartApp, see below
    [string]$MessageDoneTitle = 'Your phone extension is ready',
    [string]$MessageDoneBody  = '',            # default depends on -StartApp, see below
    [string]$MessageFailTitle = 'The phone extension could not be configured automatically',
    [string]$MessageFailBody  = 'You can keep working as usual and contact support if needed.',
    [int]$MessageDoneSeconds  = 4,             # how long the "done" text stays before the pop-up closes
    [int]$MessageFailSeconds  = 10,
    [switch]$DemoMessage,                      # preview only: show the pop-up (working -> done) and exit, change nothing
    [string]$LogFile = (Join-Path $env:LOCALAPPDATA 'Avaya-oneX-logon.log')
)
if (-not $MessageBody)     { $MessageBody     = if ($StartApp) { 'The system is configuring your phone extension; the softphone will start automatically afterwards...' } else { 'The system is configuring your phone extension...' } }
if (-not $MessageDoneBody) { $MessageDoneBody = if ($StartApp) { 'Avaya one-X Communicator is starting now, please wait...' } else { 'You can start Avaya one-X Communicator now.' } }

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# ----------------------------------------------------------------------------------------------------------
# constants (from the binaries)
# ----------------------------------------------------------------------------------------------------------
$CredTarget   = 'Avaya one-X Communicator | Sip'
$EngineNs     = 'http://xml.avaya.com/endpointAPI'
$DataDir      = Join-Path $env:APPDATA 'Avaya\Avaya one-X Communicator'
$EngineCfg    = Join-Path $DataDir 'config.xml'
$UiCfg        = Join-Path $DataDir 'onexcuiconfig.xml'
$ProtocolCode = @{ 'SIP' = 0; 'H323' = 1 }[$Protocol]      # etSignalProtocol: eSIP=0, eH323=1

# Complete onexcuiconfig.xml exactly as the UI generates it on first run (XmlSerializer output), used to seed
# brand-new profiles. Placeholders are filled by New-UiConfigFromTemplate.
$UiConfigTemplate = @'
<?xml version="1.0"?>
<UserData xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns="http://xml.avaya.com/endpointAPI">
  <Application>
    <BypassPortLogic>false</BypassPortLogic>
    <BypassRecovery>false</BypassRecovery>
    <CultureName>{{CULTURE}}</CultureName>
    <LastTuningWizardVersionRun>0</LastTuningWizardVersionRun>
    <AutoLogin>{{AUTOLOGIN}}</AutoLogin>
    <ShowDTMF>false</ShowDTMF>
    <StatsUpdateFreq>5000</StatsUpdateFreq>
    <AutoDiscoverDateTime>{{NOW}}</AutoDiscoverDateTime>
    <TimeOutDeviceChangeNotification>10</TimeOutDeviceChangeNotification>
    <TimeOutNewDeviceNotification>60</TimeOutNewDeviceNotification>
    <TimeOutSmallSizedNotification>60</TimeOutSmallSizedNotification>
    <SignalProtocol>{{SIGNALPROTOCOL}}</SignalProtocol>
    <RunWizard>{{RUNWIZARD}}</RunWizard>
    <RunOneXCESWizard>false</RunOneXCESWizard>
    <CESLoginTimeout>30</CESLoginTimeout>
  </Application>
  <Diagnostics>
    <EnableDiagnosticLogging>false</EnableDiagnosticLogging>
    <SelectedDiagnosticLoggingIssue />
    <LogLevel>ERROR</LogLevel>
    <SelectedCategories />
    <LogFileSize>2</LogFileSize>
    <APILogLevel>ERROR</APILogLevel>
    <APISelectedCategories />
    <AVCLogLevel>ERROR</AVCLogLevel>
    <AVCSelectedCategories />
  </Diagnostics>
  <Display>
    <DisplayCallAlerts>true</DisplayCallAlerts>
    <LineDisplayVisible>false</LineDisplayVisible>
    <PanelPhoneVisible>false</PanelPhoneVisible>
    <MainWindowPosition>
      <Left>-1</Left>
      <Top>-1</Top>
      <Width>-1</Width>
      <Height>-1</Height>
    </MainWindowPosition>
    <ShowBalloonTip>true</ShowBalloonTip>
    <InboxHeight>195</InboxHeight>
    <InboxWidth>480</InboxWidth>
    <InboxDisplayMode>None</InboxDisplayMode>
    <ContactDisplayNameFormatFirstLast>true</ContactDisplayNameFormatFirstLast>
    <MinimizeToTaskTray>true</MinimizeToTaskTray>
    <ShowLineDisplayInCallToast>false</ShowLineDisplayInCallToast>
    <DisplayTeamCallAlert>true</DisplayTeamCallAlert>
  </Display>
  <Messaging>
    <MessageAccessMode>DialNumber</MessageAccessMode>
    <EnableMessageAccess>false</EnableMessageAccess>
    <MessageAccessNumber />
    <MessageAccessApplication />
    <MessageAccessWebPage />
  </Messaging>
  <Features>
    <PortalLogoffDelay>0</PortalLogoffDelay>
    <ContactLookupDelay>500</ContactLookupDelay>
    <EnableWipeToDial>true</EnableWipeToDial>
    <EnableCCEIntegration>true</EnableCCEIntegration>
    <SuppressPromptingForURIMakeCall>false</SuppressPromptingForURIMakeCall>
  </Features>
  <Dialpad>
    <FloatLocation_x>-1234</FloatLocation_x>
    <FloatLocation_y>-1234</FloatLocation_y>
    <DockPosition>BOTTOM</DockPosition>
    <Visible>false</Visible>
    <ExpandedFeaturesSize_width>469</ExpandedFeaturesSize_width>
    <ExpandedFeaturesSize_height>103</ExpandedFeaturesSize_height>
    <ExpandedFeaturesVisible>false</ExpandedFeaturesVisible>
  </Dialpad>
  <Conferencing>
    <FloatLocation_x>-1234</FloatLocation_x>
    <FloatLocation_y>-1234</FloatLocation_y>
    <DockPosition>FLOAT</DockPosition>
    <Visible>false</Visible>
    <ParticipantsListSize_width>0</ParticipantsListSize_width>
    <ParticipantsListSize_height>300</ParticipantsListSize_height>
  </Conferencing>
  <Audio>
    <MaxAGCComfortLevel>28000</MaxAGCComfortLevel>
    <MinAGCComfortLevel>4000</MinAGCComfortLevel>
    <AgcTargetSignalLevel>5600</AgcTargetSignalLevel>
    <MuteRinging>false</MuteRinging>
    <AlwaysUseLWMValue>false</AlwaysUseLWMValue>
  </Audio>
  <Video>
    <DisplayVideoOnLogin>true</DisplayVideoOnLogin>
    <WindowAlwaysOnTop>false</WindowAlwaysOnTop>
    <ShowFullScreenWarning>true</ShowFullScreenWarning>
    <StretchFullScreenVideo>false</StretchFullScreenVideo>
    <WindowPosition>
      <Left>-1</Left>
      <Top>-1</Top>
      <Width>-1</Width>
      <Height>-1</Height>
    </WindowPosition>
    <DisableScreenSaverOnVideoCall>false</DisableScreenSaverOnVideoCall>
    <EnableMultiMonitorChangePolling>true</EnableMultiMonitorChangePolling>
    <MultiMonitorChangePollingTickDuration>10</MultiMonitorChangePollingTickDuration>
  </Video>
  <InstantMessaging>
    <EnableLocalArchival>false</EnableLocalArchival>
    <EnableServerArchival>false</EnableServerArchival>
    <CurrentFontName>Arial</CurrentFontName>
    <CurrentFontStyle>Normal</CurrentFontStyle>
    <CurrentFontWeight>Normal</CurrentFontWeight>
    <CurrentFontSize>12</CurrentFontSize>
    <CurrentFontColor>Black</CurrentFontColor>
    <CurrentFontColorValue>#FF000000</CurrentFontColorValue>
    <EnableNumberParsing>true</EnableNumberParsing>
    <EnableLinkParsing>true</EnableLinkParsing>
    <EnableUserIdleTimer>true</EnableUserIdleTimer>
    <UserIdleTimeout>10</UserIdleTimeout>
    <ArchivalDuration>30</ArchivalDuration>
    <MaxTypeTime>10</MaxTypeTime>
  </InstantMessaging>
  <QualityOfService>
    <UserSpecifiedDSCPValueForAudio>46</UserSpecifiedDSCPValueForAudio>
    <UserSpecifiedLayer2PriorityValueForAudio>6</UserSpecifiedLayer2PriorityValueForAudio>
  </QualityOfService>
  <HotKeys>
    <KeySet>
      <HotKey>
        <Type>CallAnswer</Type>
        <Key>65</Key>
        <Modifiers>3</Modifiers>
        <IsGlobal>true</IsGlobal>
        <ResourceKey />
      </HotKey>
      <HotKey>
        <Type>CallEnd</Type>
        <Key>69</Key>
        <Modifiers>3</Modifiers>
        <IsGlobal>true</IsGlobal>
        <ResourceKey />
      </HotKey>
      <HotKey>
        <Type>ApplicationShowHide</Type>
        <Key>89</Key>
        <Modifiers>1</Modifiers>
        <IsGlobal>true</IsGlobal>
        <ResourceKey />
      </HotKey>
      <HotKey>
        <Type>CallFromClipboard</Type>
        <Key>87</Key>
        <Modifiers>1</Modifiers>
        <IsGlobal>true</IsGlobal>
        <ResourceKey />
      </HotKey>
    </KeySet>
  </HotKeys>
  <SoundRegistryKeys>
    <RegistryKeys>
      <SoundsRegistryKeys>
        <Key>OneXC_IMAlert</Key>
        <SoundFile>{{INSTALLPATH}}waveFiles\incoming_im.wav</SoundFile>
      </SoundsRegistryKeys>
      <SoundsRegistryKeys>
        <Key>OneXC_InternalCallAlert</Key>
        <SoundFile>{{INSTALLPATH}}waveFiles\ringinside.wav</SoundFile>
      </SoundsRegistryKeys>
      <SoundsRegistryKeys>
        <Key>OneXC_ExternalCallAlert</Key>
        <SoundFile>{{INSTALLPATH}}waveFiles\ringoutside.wav</SoundFile>
      </SoundsRegistryKeys>
      <SoundsRegistryKeys>
        <Key>OneXC_BridgedAlert</Key>
        <SoundFile>{{INSTALLPATH}}waveFiles\ringinside.wav</SoundFile>
      </SoundsRegistryKeys>
      <SoundsRegistryKeys>
        <Key>OneXC_TeamAlert</Key>
        <SoundFile>{{INSTALLPATH}}waveFiles\ringinside.wav</SoundFile>
      </SoundsRegistryKeys>
      <SoundsRegistryKeys>
        <Key>OneXC_CallPickupAlert</Key>
        <SoundFile>{{INSTALLPATH}}waveFiles\ringinside.wav</SoundFile>
      </SoundsRegistryKeys>
    </RegistryKeys>
  </SoundRegistryKeys>
</UserData>
'@

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $Level, $Message
    Write-Verbose $line
    if ($Level -ne 'INFO') { Write-Host $line } else { Write-Host $line -ForegroundColor Gray }
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch { }
}

# ----------------------------------------------------------------------------------------------------------
# Active Directory (ADSI only - no RSAT needed)
# ----------------------------------------------------------------------------------------------------------
function Get-CurrentUserAdAttribute {
    param([Parameter(Mandatory)][string]$Name)
    if (-not $env:USERDNSDOMAIN) { Write-Log "Not logged on with a domain account (USERDNSDOMAIN empty) - cannot read AD attribute '$Name'." 'WARN'; return $null }
    # bind directly to the current user object by SID (serverless binding, uses the logon DC). Retried a few times
    # because at logon (VDI / scheduled task) the network or DC may not be reachable during the first seconds.
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    for ($attempt = 1; $attempt -le $AdRetries; $attempt++) {
        try {
            $user = [ADSI]("LDAP://<SID=$sid>")
            $val  = $user.Properties[$Name]
            if ($val -and $val.Count -gt 0 -and $val[0]) { return [string]$val[0] }
            return $null                                   # bound fine, attribute empty
        } catch {
            Write-Log "AD bind attempt $attempt/$AdRetries failed: $($_.Exception.Message)" 'WARN'
            if ($attempt -lt $AdRetries) { Start-Sleep -Seconds $AdRetryDelaySeconds }
        }
    }
    Write-Log "SID bind failed $AdRetries times; trying sAMAccountName search." 'WARN'
    try {
        $searcher = New-Object System.DirectoryServices.DirectorySearcher
        $searcher.Filter = "(&(objectCategory=person)(objectClass=user)(sAMAccountName=$($env:USERNAME)))"
        [void]$searcher.PropertiesToLoad.Add($Name)
        $r = $searcher.FindOne()
        if ($r -and $r.Properties[$Name.ToLower()].Count -gt 0) { return [string]$r.Properties[$Name.ToLower()][0] }
    } catch {
        Write-Log "AD search failed: $($_.Exception.Message)" 'WARN'
    }
    return $null
}

# ----------------------------------------------------------------------------------------------------------
# Custom password scheme hook. Many organisations derive the station security code from the extension with a
# private arithmetic rule - implement yours here (return the code as a string) and run the script without
# -Password / -PasswordAdAttribute / -PasswordSameAsExtension. By default the hook refuses, so nobody gets a
# silently wrong password.
# ----------------------------------------------------------------------------------------------------------
function Get-DerivedStationPassword {
    param([Parameter(Mandatory)][string]$Extension)
    # EXAMPLE (uncomment / adapt):  extension digits reversed
    # return -join ($Extension.ToCharArray()[($Extension.Length - 1)..0])
    throw "No password source: use -Password, -PasswordAdAttribute or -PasswordSameAsExtension, or implement Get-DerivedStationPassword."
}

# ----------------------------------------------------------------------------------------------------------
# Windows Credential Manager (advapi32 CredWriteW) - same layout as the Avaya engine writes
# ----------------------------------------------------------------------------------------------------------
if (-not ('OneXCred' -as [type])) {
Add-Type -Language CSharp -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class OneXCred
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct CREDENTIAL
    {
        public uint Flags; public uint Type; public string TargetName; public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize; public IntPtr CredentialBlob; public uint Persist;
        public uint AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName;
    }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredWrite(ref CREDENTIAL cred, uint flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredRead(string target, uint type, uint flags, out IntPtr cred);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern void CredFree(IntPtr cred);

    // Blob layout used by AvayaFlareEngineDLL (CWinCredentialAdaptor::WriteCredential): UTF-16LE chars + one 0x00 byte
    public static int Write(string target, string userName, string password, uint persist)
    {
        byte[] utf16 = Encoding.Unicode.GetBytes(password ?? "");
        byte[] blob = new byte[utf16.Length + 1];
        Buffer.BlockCopy(utf16, 0, blob, 0, utf16.Length);
        blob[blob.Length - 1] = 0;
        CREDENTIAL c = new CREDENTIAL();
        c.Type = 1; /* CRED_TYPE_GENERIC */
        c.TargetName = target; c.UserName = userName; c.Persist = persist;
        c.CredentialBlobSize = (uint)blob.Length; c.CredentialBlob = Marshal.AllocHGlobal(blob.Length);
        try {
            Marshal.Copy(blob, 0, c.CredentialBlob, blob.Length);
            if (!CredWrite(ref c, 0)) return Marshal.GetLastWin32Error();
            return 0;
        } finally { Marshal.FreeHGlobal(c.CredentialBlob); Array.Clear(blob, 0, blob.Length); Array.Clear(utf16, 0, utf16.Length); }
    }
    // returns "userName|persist|blobSize" or null if the credential does not exist (never returns the secret)
    public static string Describe(string target)
    {
        IntPtr p; if (!CredRead(target, 1, 0, out p)) return null;
        try { CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
              return c.UserName + "|" + c.Persist + "|" + c.CredentialBlobSize; }
        finally { CredFree(p); }
    }
}
"@
}

function Set-OneXCredential {
    param([Parameter(Mandatory)][string]$UserName, [Parameter(Mandatory)][string]$Secret)
    $rc = [OneXCred]::Write($CredTarget, $UserName, $Secret, 3)          # CRED_PERSIST_ENTERPRISE (what the app uses)
    if ($rc -ne 0) {
        Write-Log "CredWrite with Persist=ENTERPRISE failed (Win32 $rc) - retrying with LOCAL_MACHINE." 'WARN'
        $rc = [OneXCred]::Write($CredTarget, $UserName, $Secret, 2)      # CRED_PERSIST_LOCAL_MACHINE
    }
    if ($rc -ne 0) { throw "CredWrite failed with Win32 error $rc" }
    Write-Log "Credential '$CredTarget' written: UserName=$UserName, blob=$([Text.Encoding]::Unicode.GetByteCount($Secret) + 1) bytes ($([OneXCred]::Describe($CredTarget)))."
}

# ----------------------------------------------------------------------------------------------------------
# calm on-screen notice (WPF, RTL) on a background STA runspace. The UI thread polls a synchronized hashtable
# every 200 ms, so the main script only sets fields (no cross-thread script blocks). Never throws.
# ----------------------------------------------------------------------------------------------------------
$script:Notice = $null
function Show-Notice {
    param([string]$Title, [string]$Body)
    if ($NoMessage) { return }
    try {
        $n = [hashtable]::Synchronized(@{ Title = $Title; Body = $Body; Mode = 'working'; Close = $false; Ready = $false; Closed = $false; Error = $null; Rtl = [bool]$MessageRightToLeft })
        $rs = [runspacefactory]::CreateRunspace(); $rs.ApartmentState = 'STA'; $rs.ThreadOptions = 'ReuseThread'; $rs.Open()
        $rs.SessionStateProxy.SetVariable('N', $n)
        $ps = [powershell]::Create(); $ps.Runspace = $rs
        [void]$ps.AddScript({
            try {
                Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
                [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Avaya one-X Communicator" WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize"
        ShowInTaskbar="False" Topmost="True" ShowActivated="False" WindowStartupLocation="CenterScreen" SizeToContent="WidthAndHeight"
        FontFamily="Segoe UI" TextOptions.TextFormattingMode="Display">
  <Border Background="#F7F9FC" CornerRadius="10" BorderBrush="#D6DEE8" BorderThickness="1" Padding="26,22,26,20" Margin="16" MinWidth="440" MaxWidth="560">
    <Border.Effect><DropShadowEffect BlurRadius="16" ShadowDepth="0" Opacity="0.22"/></Border.Effect>
    <StackPanel>
      <StackPanel Orientation="Horizontal">
        <TextBlock x:Name="IconText" Text="&#9742;" FontSize="26" Foreground="#3B7DD8" Margin="0,0,12,0" VerticalAlignment="Center"/>
        <TextBlock x:Name="TitleText" FontSize="18" FontWeight="SemiBold" Foreground="#233044" VerticalAlignment="Center" TextWrapping="Wrap" MaxWidth="440"/>
      </StackPanel>
      <TextBlock x:Name="BodyText" FontSize="15" Foreground="#4A5568" Margin="0,10,0,14" TextWrapping="Wrap" MaxWidth="480" LineHeight="22"/>
      <ProgressBar x:Name="Progress" IsIndeterminate="True" Height="6" Foreground="#3B7DD8" Background="#E3EAF3" BorderThickness="0"/>
      <TextBlock Text="Avaya one-X Communicator" FontSize="11" Foreground="#8A97A8" Margin="0,10,0,0" HorizontalAlignment="Left" FlowDirection="LeftToRight"/>
    </StackPanel>
  </Border>
</Window>
'@
                $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
                if ($N.Rtl) { $w.FlowDirection = 'RightToLeft' }
                $title = $w.FindName('TitleText'); $body = $w.FindName('BodyText'); $prog = $w.FindName('Progress'); $icon = $w.FindName('IconText')
                $title.Text = $N.Title; $body.Text = $N.Body
                $timer = New-Object System.Windows.Threading.DispatcherTimer
                $timer.Interval = [TimeSpan]::FromMilliseconds(200)
                $timer.Add_Tick({
                    if ($N.Close) { $timer.Stop(); $w.Close(); return }
                    if ($title.Text -ne $N.Title) { $title.Text = $N.Title }
                    if ($body.Text  -ne $N.Body)  { $body.Text  = $N.Body }
                    switch ($N.Mode) {
                        'done'   { if ($prog.Visibility -ne 'Collapsed') { $prog.Visibility = 'Collapsed'; $icon.Text = [string][char]0x2713; $icon.Foreground = '#2E9E6B' } }
                        'failed' { if ($prog.Visibility -ne 'Collapsed') { $prog.Visibility = 'Collapsed'; $icon.Text = [string][char]0x2139; $icon.Foreground = '#6B7A90' } }
                    }
                })
                $w.Add_Loaded({ $N.Ready = $true; $timer.Start() })
                $w.Add_Closed({ $N.Closed = $true })
                [void]$w.ShowDialog()
            } catch { $N.Error = $_.Exception.Message; $N.Ready = $true; $N.Closed = $true }
        })
        $handle = $ps.BeginInvoke()
        $script:Notice = @{ Data = $n; PS = $ps; RS = $rs; Handle = $handle }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while (-not $n.Ready -and $sw.Elapsed.TotalSeconds -lt 6) { Start-Sleep -Milliseconds 100 }
        if ($n.Error) { Write-Log "On-screen message could not be shown: $($n.Error)" 'WARN' } else { Write-Log "On-screen message shown." }
    } catch { Write-Log "On-screen message could not be shown: $($_.Exception.Message)" 'WARN'; $script:Notice = $null }
}
function Test-ProcessHasVisibleWindow {
    # true when the process owns ANY visible top-level window (owned dialogs included - Process.MainWindowHandle misses those)
    param([Parameter(Mandatory)][string]$ProcessName)
    if (-not ('OneXWin' -as [type])) {
Add-Type -Language CSharp -TypeDefinition @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class OneXWin {
    delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    public static bool HasVisibleWindow(int[] pids) {
        bool found = false; var set = new HashSet<int>(pids);
        EnumWindows((h, l) => { uint pid; GetWindowThreadProcessId(h, out pid); if (set.Contains((int)pid) && IsWindowVisible(h)) { found = true; return false; } return true; }, IntPtr.Zero);
        return found;
    }
}
"@
    }
    $pids = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | ForEach-Object { [int]$_.Id })
    if ($pids.Count -eq 0) { return $false }
    return [OneXWin]::HasVisibleWindow([int[]]$pids)
}
function Set-Notice {
    param([string]$Title, [string]$Body, [ValidateSet('working', 'done', 'failed')][string]$Mode = 'working')
    if (-not $script:Notice) { return }
    $d = $script:Notice.Data; if ($Title) { $d.Title = $Title }; if ($Body) { $d.Body = $Body }; $d.Mode = $Mode
}
function Close-Notice {
    param([int]$AfterSeconds = 0)
    if (-not $script:Notice) { return }
    try {
        if ($AfterSeconds -gt 0 -and -not $script:Notice.Data.Closed) { Start-Sleep -Seconds $AfterSeconds }
        $script:Notice.Data.Close = $true
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while (-not $script:Notice.Data.Closed -and $sw.Elapsed.TotalSeconds -lt 3) { Start-Sleep -Milliseconds 100 }
        try { $script:Notice.PS.Stop(); $script:Notice.PS.Dispose(); $script:Notice.RS.Close(); $script:Notice.RS.Dispose() } catch { }
    } catch { }
    $script:Notice = $null
}

# ----------------------------------------------------------------------------------------------------------
# XML helpers (write like the app: UTF-8 without BOM, CRLF)
# ----------------------------------------------------------------------------------------------------------
function Save-Xml {
    param([xml]$Doc, [string]$Path, [bool]$OmitDeclaration)
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $settings.OmitXmlDeclaration = $OmitDeclaration
    $settings.Indent = $false                        # whitespace of the loaded file is preserved (PreserveWhitespace)
    $settings.NewLineChars = "`r`n"
    $w = [System.Xml.XmlWriter]::Create($Path, $settings)
    try { $Doc.Save($w) } finally { $w.Close() }
}

function Set-EngineParameter {
    # config.xml:  <ConfigData xmlns=ns><version>1</version><parameter><name>X</name><value>Y</value></parameter>...</ConfigData>
    param([xml]$Doc, [string]$Name, [string]$Value)
    $nsm = New-Object System.Xml.XmlNamespaceManager($Doc.NameTable); $nsm.AddNamespace('a', $EngineNs)
    $node = $Doc.SelectSingleNode("/a:ConfigData/a:parameter[a:name='$Name']/a:value", $nsm)
    if ($node) {
        if ($node.InnerText -eq $Value) { return $false }
        $node.InnerText = $Value
    } else {
        $root = $Doc.DocumentElement
        $p = $Doc.CreateElement('parameter', $EngineNs)
        $n = $Doc.CreateElement('name', $EngineNs);  $n.InnerText = $Name
        $v = $Doc.CreateElement('value', $EngineNs); $v.InnerText = $Value
        [void]$p.AppendChild($Doc.CreateWhitespace("`r`n")); [void]$p.AppendChild($n); [void]$p.AppendChild($Doc.CreateWhitespace("`r`n")); [void]$p.AppendChild($v); [void]$p.AppendChild($Doc.CreateWhitespace("`r`n"))
        [void]$root.AppendChild($p); [void]$root.AppendChild($Doc.CreateWhitespace("`r`n"))
    }
    return $true
}

function Update-EngineConfig {
    param([System.Collections.IDictionary]$Parameters)
    if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null; Write-Log "Created $DataDir" }
    $doc = New-Object System.Xml.XmlDocument
    $doc.PreserveWhitespace = $true
    if (Test-Path $EngineCfg) {
        try { $doc.Load($EngineCfg) } catch { Write-Log "config.xml unreadable ($($_.Exception.Message)) - recreating it." 'WARN'; $doc = $null }
    }
    if (-not $doc -or -not $doc.DocumentElement) {
        $doc = New-Object System.Xml.XmlDocument; $doc.PreserveWhitespace = $true
        $doc.LoadXml("<ConfigData xmlns=`"$EngineNs`">`r`n<version>1</version>`r`n</ConfigData>")
    }
    $changed = $false
    foreach ($k in $Parameters.Keys) { if (Set-EngineParameter -Doc $doc -Name $k -Value ([string]$Parameters[$k])) { $changed = $true; Write-Log "config.xml: $k = $($Parameters[$k])" } }
    if ($changed) { Save-Xml -Doc $doc -Path $EngineCfg -OmitDeclaration $true; Write-Log "Saved $EngineCfg" } else { Write-Log "config.xml already up to date." }
}

function Get-OneXInstallPath {
    foreach ($k in 'HKLM:\SOFTWARE\WOW6432Node\Avaya\Avaya one-X Communicator\Settings', 'HKLM:\SOFTWARE\Avaya\Avaya one-X Communicator\Settings') {
        if (Test-Path $k) { $p = (Get-ItemProperty $k).InstallPath; if ($p) { if (-not $p.EndsWith('\')) { $p += '\' }; return $p } }
    }
    return 'C:\Program Files (x86)\Avaya\Avaya one-X Communicator\'
}

function New-UiConfigFromTemplate {
    # brand-new profile: seed a COMPLETE onexcuiconfig.xml (same document the UI generates on first run) so the
    # UI starts with our protocol choice and without the setup wizard.
    param([hashtable]$AppSettings)
    $installPath = Get-OneXInstallPath
    $culture = 'en-US'
    try { $ic = [xml](Get-Content (Join-Path $installPath 'InstallConfig.xml') -Raw); if ($ic.InstallConfig.CultureName) { $culture = $ic.InstallConfig.CultureName } } catch { }
    $auto = if ($AppSettings.ContainsKey('AutoLogin')) { $AppSettings['AutoLogin'] } else { 'false' }
    $wiz  = if ($AppSettings.ContainsKey('RunWizard')) { $AppSettings['RunWizard'] } else { 'true' }
    $xml = $UiConfigTemplate.Replace('{{SIGNALPROTOCOL}}', [string]$AppSettings['SignalProtocol']).
                             Replace('{{RUNWIZARD}}', [string]$wiz).
                             Replace('{{AUTOLOGIN}}', [string]$auto).
                             Replace('{{CULTURE}}', $culture).
                             Replace('{{INSTALLPATH}}', $installPath).
                             Replace('{{NOW}}', (Get-Date -Format 'MM/dd/yyyy HH:mm:ss'))
    [IO.File]::WriteAllText($UiCfg, $xml, (New-Object System.Text.UTF8Encoding($false)))
    Write-Log "Created $UiCfg from template (SignalProtocol=$($AppSettings['SignalProtocol']), RunWizard=$wiz, AutoLogin=$auto)."
}

function Update-UiConfig {
    # onexcuiconfig.xml is created by the UI on first run (XmlSerializer). Patch it if it exists, else seed it.
    param([hashtable]$AppSettings)
    if (-not (Test-Path $UiCfg)) { New-UiConfigFromTemplate -AppSettings $AppSettings; return }
    $doc = New-Object System.Xml.XmlDocument; $doc.PreserveWhitespace = $true; $doc.Load($UiCfg)
    $nsm = New-Object System.Xml.XmlNamespaceManager($doc.NameTable); $nsm.AddNamespace('a', $EngineNs)
    $app = $doc.SelectSingleNode('/a:UserData/a:Application', $nsm)
    if (-not $app) { Write-Log "onexcuiconfig.xml has no <Application> node - skipped." 'WARN'; return }
    $changed = $false
    foreach ($k in $AppSettings.Keys) {
        $val = [string]$AppSettings[$k]
        $n = $app.SelectSingleNode("a:$k", $nsm)
        if ($n) { if ($n.InnerText -ne $val) { $n.InnerText = $val; $changed = $true; Write-Log "onexcuiconfig.xml: $k = $val" } }
        else { $e = $doc.CreateElement($k, $EngineNs); $e.InnerText = $val; [void]$app.AppendChild($doc.CreateWhitespace("  ")); [void]$app.AppendChild($e); [void]$app.AppendChild($doc.CreateWhitespace("`r`n  ")); $changed = $true; Write-Log "onexcuiconfig.xml: added $k = $val" }
    }
    if ($changed) { Save-Xml -Doc $doc -Path $UiCfg -OmitDeclaration $false; Write-Log "Saved $UiCfg" } else { Write-Log "onexcuiconfig.xml already up to date." }
}

function Update-InstallConfig {
    # machine-wide defaults for NEW users: C:\Program Files (x86)\Avaya\Avaya one-X Communicator\InstallConfig.xml
    $file = Join-Path (Get-OneXInstallPath) 'InstallConfig.xml'
    if (-not (Test-Path $file)) { Write-Log "$file not found." 'WARN'; return }
    $doc = New-Object System.Xml.XmlDocument; $doc.PreserveWhitespace = $true; $doc.Load($file)
    $nsm = New-Object System.Xml.XmlNamespaceManager($doc.NameTable); $nsm.AddNamespace('a', $EngineNs)
    $root = $doc.DocumentElement; $changed = $false
    # SignalProtocol: default protocol for users without their own choice (0=SIP,1=H.323)
    # BypassSetupWizard: never show the first-run wizard
    # EnableVideo: false hides "Enable Video Calls" and disables video machine-wide (engine started with /enablevideo=0)
    $wanted = @(@('SignalProtocol', [string]$ProtocolCode), @('BypassSetupWizard', 'true'), @('EnableVideo', $EnableVideoCalls.IsPresent.ToString().ToLower()))
    foreach ($pair in $wanted) {
        $n = $root.SelectSingleNode("a:$($pair[0])", $nsm)
        if ($n) { if ($n.InnerText -ne $pair[1]) { $n.InnerText = $pair[1]; $changed = $true } }
        else { $e = $doc.CreateElement($pair[0], $EngineNs); $e.InnerText = $pair[1]; [void]$root.AppendChild($doc.CreateWhitespace("`t")); [void]$root.AppendChild($e); [void]$root.AppendChild($doc.CreateWhitespace("`r`n")); $changed = $true }
        Write-Log "InstallConfig.xml: $($pair[0]) = $($pair[1])"
    }
    if ($changed) {
        try {
            if (-not (Test-Path "$file.orig")) { Copy-Item $file "$file.orig" }      # keep the installer's original once
            Save-Xml -Doc $doc -Path $file -OmitDeclaration $false; Write-Log "Saved $file (original kept as InstallConfig.xml.orig)"
        } catch { Write-Log "Cannot write $file (run elevated): $($_.Exception.Message)" 'WARN' }
    } else { Write-Log "InstallConfig.xml already up to date." }
}

# ----------------------------------------------------------------------------------------------------------
# main
# ----------------------------------------------------------------------------------------------------------
$script:Outcome = 'working'      # working | skipped | done | failed  (drives what the pop-up shows at the end)
try {
    Write-Log "=== Set-OneXCommunicatorAccount start (user=$env:USERDOMAIN\$env:USERNAME, host=$env:COMPUTERNAME) ==="

    if ($DemoMessage) { Show-Notice -Title $MessageTitle -Body $MessageBody; Start-Sleep -Seconds 6; $script:Outcome = 'done'; Write-Log "=== demo message done ==="; exit 0 }

    # 0) machine-wide defaults (InstallConfig.xml in the install dir; needs admin) - done first so that
    #    -MachineDefaultsOnly works on a master image where the admin has no extension of his own
    if ($SetMachineDefaults -or $MachineDefaultsOnly) {
        Update-InstallConfig
        if ($MachineDefaultsOnly) { Write-Log "=== done (machine defaults only) ==="; $script:Outcome = 'skipped'; exit 0 }
    }

    # calm "please wait" pop-up (closes by itself, see finally)
    Show-Notice -Title $MessageTitle -Body $MessageBody

    # 1) extension
    if (-not $Extension) {
        $Extension = Get-CurrentUserAdAttribute -Name $AdAttribute
        if (-not $Extension) { Write-Log "No extension found in AD attribute '$AdAttribute' for $env:USERNAME - nothing to do." 'WARN'; $script:Outcome = 'skipped'; exit 0 }
        Write-Log "AD $AdAttribute = $Extension"
    }
    $Extension = $Extension.Trim()
    if ($Extension -notmatch '^[0-9]{2,15}$') { throw "Extension '$Extension' does not look like a valid extension." }

    # 2) password: -Password (fixed) > -PasswordAdAttribute > -PasswordSameAsExtension > custom hook
    if ($Password) { Write-Log "Password: fixed value from -Password." }
    elseif ($PasswordAdAttribute) {
        $Password = Get-CurrentUserAdAttribute -Name $PasswordAdAttribute
        if (-not $Password) { throw "AD attribute '$PasswordAdAttribute' is empty - no password." }
        Write-Log "Password: taken from AD attribute '$PasswordAdAttribute'."
    }
    elseif ($PasswordSameAsExtension) { $Password = $Extension; Write-Log "Password: same as extension." }
    else { $Password = Get-DerivedStationPassword -Extension $Extension; Write-Log "Password: derived from extension by Get-DerivedStationPassword ($($Password.Length) chars)." }

    # 3) protocol specific parameters
    if ($Protocol -eq 'SIP' -and -not $SipDomain) { throw "-SipDomain is required for -Protocol SIP." }
    if (-not $ServerList -or $ServerList.Count -eq 0) { throw "-ServerList is required (H.323 gatekeeper / SIP controller addresses)." }
    # accept both -ServerList a,b (array) and -ServerList "a,b" (single string, which is what -File mode delivers)
    $serverCsv = ($ServerList | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join ','

    # 4) the app must not be running
    $proc = Get-Process -Name onexcui -ErrorAction SilentlyContinue
    $wasRunning = [bool]$proc
    if ($proc -and $IgnoreRunningApp -and -not $StopRunningApp) {
        Write-Log "Avaya one-X Communicator is running - writing anyway (-IgnoreRunningApp); values apply at next start." 'WARN'
        $proc = $null; $wasRunning = $false
    }
    if ($proc) {
        if (-not $StopRunningApp) { Write-Log "Avaya one-X Communicator is running - aborting (use -StopRunningApp or -IgnoreRunningApp)." 'ERROR'; $script:Outcome = 'skipped'; exit 2 }
        Write-Log "Stopping running one-X Communicator (pid $($proc.Id -join ','))." 'WARN'
        $proc | Stop-Process -Force; Start-Sleep -Seconds 3
        Get-Process -Name oneXCEngine, onexcengine -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    }

    # 5) credential (extension + password)
    Set-OneXCredential -UserName $Extension -Secret $Password

    # 6) engine config.xml: protocol + servers + "Enable Video Calls" (+ Settings > Dialing Rules, exactly what the UI page writes)
    $params = [ordered]@{ 'SignalProtocol' = $ProtocolCode }
    if ($Protocol -eq 'H323') { $params['SipProxyServerList'] = $serverCsv }
    else                      { $params['SipControllerList'] = $serverCsv; $params['SipDomain'] = $SipDomain }
    $params['UserEnableVideo'] = [int]$EnableVideoCalls.IsPresent        # Settings > Telephony > "Enable Video Calls" checkbox
    if (-not $SkipDialingRules) {
        $params['DialPlanOutsideLineAccessCode']       = $OutsideLineAccessCode
        $params['DialPlanCountryCode']                 = $CountryCode
        $params['DialPlanAreaCode']                    = $AreaCode
        $params['DialPlanPBXPrefix']                   = $PbxPrefix
        $params['DialPlanLongDistanceAccessCode']      = $LongDistanceAccessCode
        $params['DialPlanInternationalAccessCode']     = $InternationalAccessCode
        $params['DialPlanExtensionLengthList']         = $ExtensionLength
        $params['DialPlanNationalPhoneNumbLengthList'] = $NationalNumberLength
        $params['UserEnableDialingRules']              = [int](-not $DisableDialingRules.IsPresent)
        $params['ConfirmDialStringEnabled']            = [int]$ConfirmBeforeDialing.IsPresent
        # "Include area/city code when making a local call" = DialPlanLocalCallPrefix set to the area code (part before a comma), else empty
        $params['DialPlanLocalCallPrefix']             = if ($IncludeAreaCodeForLocalCalls -and $AreaCode) { ($AreaCode -split ',')[0] } else { '' }
    }
    Update-EngineConfig -Parameters $params

    # 7) UI config onexcuiconfig.xml (protocol choice, wizard, auto-login)
    $ui = @{ 'SignalProtocol' = $ProtocolCode }
    if ($Wizard -eq 'Off') { $ui['RunWizard'] = 'false' }
    if ($AutoLogin -eq 'On')  { $ui['AutoLogin'] = 'true' }
    if ($AutoLogin -eq 'Off') { $ui['AutoLogin'] = 'false' }
    Update-UiConfig -AppSettings $ui

    # 8) (re)start the app
    if (($wasRunning -and $RestartApp) -or ($StartApp -and -not (Get-Process -Name onexcui -ErrorAction SilentlyContinue))) {
        $exe = Join-Path (Get-OneXInstallPath) 'onexcui.exe'
        if (Test-Path $exe) { Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe); Write-Log "Started $exe" }
        else { Write-Log "onexcui.exe not found at $exe - not started." 'WARN' }
    }
    Write-Log "=== done: extension $Extension, $Protocol, servers [$serverCsv] ==="
    $script:Outcome = 'done'
    exit 0
}
catch {
    Write-Log "FAILED: $($_.Exception.Message)" 'ERROR'
    $script:Outcome = 'failed'
    exit 1
}
finally {
    # pop-up: show the outcome for a moment (done/failed), or just close it (skipped / nothing to do)
    switch ($script:Outcome) {
        'done'   {
            Set-Notice -Title $MessageDoneTitle -Body $MessageDoneBody -Mode done
            if ($StartApp -and -not $DemoMessage) {
                # keep the "done" text at least ~2.5 s, then until the softphone's own window shows up (splash/login,
                # max 30 s) and get out of its way
                $sw = [Diagnostics.Stopwatch]::StartNew(); $shown = $false
                while ($sw.Elapsed.TotalSeconds -lt 30) {
                    if ($sw.Elapsed.TotalSeconds -ge 2.5 -and (Test-ProcessHasVisibleWindow -ProcessName onexcui)) { $shown = $true; break }
                    Start-Sleep -Milliseconds 250
                }
                Write-Log ("Closing message: app window {0} after {1:n1}s." -f $(if ($shown) { 'visible' } else { 'not seen' }), $sw.Elapsed.TotalSeconds)
                Close-Notice
            } else { Close-Notice -AfterSeconds $MessageDoneSeconds }
        }
        'failed' { Set-Notice -Title $MessageFailTitle -Body $MessageFailBody -Mode failed; Close-Notice -AfterSeconds $MessageFailSeconds }
        default  { Close-Notice }
    }
}
