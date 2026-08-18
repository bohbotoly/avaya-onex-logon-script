<#
.SYNOPSIS
    Installs (or removes) the "configure Avaya one-X Communicator account at logon" Scheduled Task on a machine /
    Citrix master image - no GPO needed. Run ONCE, ELEVATED, on the master image; every VDA cloned from it inherits
    the task (tasks live in C:\Windows\System32\Tasks and the registry).

.DESCRIPTION
    The task:
      * Trigger   : At log on of ANY user (+ short delay so network/DC are reachable)
      * Principal : group BUILTIN\Users, "run only when user is logged on"  -> runs in the logging-on user's own
                    session and identity (needed: Credential Manager, %APPDATA%, AD read of the user's own object)
      * Action    : powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden
                    -File "<InstallDir>\Set-OneXCommunicatorAccount.ps1" <TaskArguments>
      * Settings  : multiple instances in parallel (several users logging on to a shared XenApp server at the same
                    time), 10 min limit, start when available, no battery restrictions, RunLevel Limited.
    The script itself is copied to <InstallDir> (default C:\Program Files\Avaya-oneX-LogonScript, admin-only
    write, users read/execute), so nothing depends on a network share at logon.

.PARAMETER TaskArguments
    Arguments passed to Set-OneXCommunicatorAccount.ps1 (mandatory), e.g.
      '-ServerList 192.0.2.10 -Password 123456 -CountryCode 44 -AreaCode 20 -AutoLogin On -StartApp'
    -StartApp: the task launches one-X Communicator itself when done - keep the app's own "run at Windows logon"
    option OFF (the pop-up tells the user the softphone will start automatically). Extension comes from AD
    (extensionAttribute11); choose a password source (-Password / -PasswordAdAttribute / -PasswordSameAsExtension
    or your own Get-DerivedStationPassword). -NoMessage runs silently; -MessageRightToLeft + -Message* for other
    languages. Use switches only - powershell.exe -File cannot pass $true/$false values.

.PARAMETER Delay
    Logon trigger delay (ISO 8601), default PT20S. Gives the session/network time to come up before the AD read.

.PARAMETER SkipMachineDefaults
    By default the installer also runs the script with -MachineDefaultsOnly (elevated) so InstallConfig.xml in the
    one-X install dir gets SignalProtocol=1 (H.323 default), BypassSetupWizard=true and EnableVideo=false (video
    option removed machine-wide). -SkipMachineDefaults leaves InstallConfig.xml alone.

.PARAMETER MachineDefaultsArguments
    Extra arguments for that machine-defaults run, e.g. '-Protocol SIP' or '-EnableVideoCalls'.

.PARAMETER Uninstall
    Remove the task (and the installed script folder). InstallConfig.xml is not reverted (InstallConfig.xml.orig
    next to it holds the installer's original).

.PARAMETER RunNow
    After installing, start the task once in the current session (quick test).

.EXAMPLE
    # on the master image, elevated PowerShell, from the folder that contains both scripts:
    .\Install-OneXLogonTask.ps1 -TaskArguments '-ServerList 192.0.2.10 -Password 123456 -CountryCode 44 -AreaCode 20 -AutoLogin On -StartApp'
    .\Install-OneXLogonTask.ps1 -TaskArguments '-ServerList 192.0.2.10,192.0.2.11 -PasswordSameAsExtension -AutoLogin On -StartApp -NoMessage'
    .\Install-OneXLogonTask.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [string]$InstallDir    = (Join-Path $env:ProgramFiles 'Avaya-oneX-LogonScript'),
    [string]$ScriptSource  = (Join-Path $PSScriptRoot 'Set-OneXCommunicatorAccount.ps1'),
    [string]$TaskPath      = '\Avaya\',
    [string]$TaskName      = 'one-X Communicator - configure account at logon',
    [Parameter(Mandatory)][string]$TaskArguments,      # e.g. '-ServerList 192.0.2.10 -Password 123456 -CountryCode 44 -AreaCode 20 -AutoLogin On -StartApp'
    [string]$Delay         = 'PT20S',
    [switch]$SkipMachineDefaults,
    [string]$MachineDefaultsArguments = '',
    [switch]$Uninstall,
    [switch]$RunNow
)
$ErrorActionPreference = 'Stop'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw "Run this installer in an ELEVATED PowerShell (task with a group principal + write to Program Files need admin rights)." }

$scriptTarget = Join-Path $InstallDir 'Set-OneXCommunicatorAccount.ps1'

if ($Uninstall) {
    $t = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($t) { Unregister-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -Confirm:$false; Write-Host "Removed task $TaskPath$TaskName" }
    else    { Write-Host "Task $TaskPath$TaskName not present." }
    if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force; Write-Host "Removed $InstallDir" }
    return
}

# 1) copy the script to a protected local folder
if (-not (Test-Path $ScriptSource)) { throw "Script not found: $ScriptSource" }
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
Copy-Item -Path $ScriptSource -Destination $scriptTarget -Force
Write-Host "Script installed: $scriptTarget"

# 2) build the task
$psExe  = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$action = New-ScheduledTaskAction -Execute $psExe -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" {1}' -f $scriptTarget, $TaskArguments)

$trigger = New-ScheduledTaskTrigger -AtLogOn            # any user
$trigger.Delay = $Delay                                  # e.g. PT20S

# principal = local group Users (SID S-1-5-32-545, name resolved for localized OS) -> runs as the logging-on user
$usersGroup = (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-545')).Translate([System.Security.Principal.NTAccount]).Value
$principal  = New-ScheduledTaskPrincipal -GroupId $usersGroup -RunLevel Limited

$settings = New-ScheduledTaskSettingsSet -MultipleInstances Parallel -ExecutionTimeLimit (New-TimeSpan -Minutes 10) `
              -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Compatibility Win8

$task = New-ScheduledTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
          -Description 'Configures the Avaya one-X Communicator account (extension from AD extensionAttribute11, station password, H.323 server, dialing rules) for the user who logs on. Installed by Install-OneXLogonTask.ps1.'

Register-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -InputObject $task -Force | Out-Null
$reg = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName
Write-Host ("Task registered : {0}{1}  (state {2})" -f $reg.TaskPath, $reg.TaskName, $reg.State)
Write-Host ("  principal     : {0}  (RunLevel {1})" -f $reg.Principal.GroupId, $reg.Principal.RunLevel)
Write-Host ("  trigger       : at logon of any user, delay {0}" -f $reg.Triggers[0].Delay)
Write-Host ("  action        : {0} {1}" -f $reg.Actions[0].Execute, $reg.Actions[0].Arguments)

# 3) machine-wide defaults in InstallConfig.xml (H.323 default, no wizard, video off) - elevated here anyway
if (-not $SkipMachineDefaults) {
    Write-Host "Applying machine defaults (InstallConfig.xml)..."
    $mdArgs = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $scriptTarget, '-MachineDefaultsOnly', '-LogFile', (Join-Path $env:TEMP 'Avaya-oneX-machinedefaults.log'))
    if ($MachineDefaultsArguments) { $mdArgs += ($MachineDefaultsArguments -split ' ') }
    & $psExe @mdArgs
    if ($LASTEXITCODE -ne 0) { Write-Warning "Machine defaults step returned exit code $LASTEXITCODE (see $env:TEMP\Avaya-oneX-machinedefaults.log)" }
}

if ($RunNow) {
    Start-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName
    Write-Host "Task started in the current session - check %LOCALAPPDATA%\Avaya-oneX-logon.log of this user."
}
