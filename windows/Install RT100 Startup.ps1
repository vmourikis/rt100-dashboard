[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$account = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($account)
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this script from an administrator Windows PowerShell window.'
}

$dashboard = Join-Path $PSScriptRoot 'RT100-Dashboard.ps1'
$runtime = Join-Path (Split-Path $PSScriptRoot -Parent) 'work'
$startup = Join-Path $PSScriptRoot 'RT100-Startup.ps1'
if (!(Test-Path -LiteralPath $dashboard) -or !(Test-Path -LiteralPath $startup)) {
    throw 'The dashboard startup files are missing.'
}
$action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') `
    -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}" -Dashboard "{1}" -Runtime "{2}"' -f $startup, $dashboard, $runtime) `
    -WorkingDirectory $PSScriptRoot
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $account.Name
$taskPrincipal = New-ScheduledTaskPrincipal -UserId $account.Name -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName 'RT100 Dashboard' -Action $action -Trigger $trigger -Settings $settings `
    -Principal $taskPrincipal -Description 'Feed live PC metrics to the detachable RT100 display at Windows sign-in.' -Force
