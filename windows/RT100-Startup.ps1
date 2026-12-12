param(
    [Parameter(Mandatory)][string]$Dashboard,
    [Parameter(Mandatory)][string]$Runtime
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $Runtime | Out-Null
$stop = Join-Path $Runtime 'rt100-live.stop'
$log = Join-Path $Runtime 'rt100-patched-live.log'
if (Test-Path -LiteralPath $stop) { Remove-Item -LiteralPath $stop }
while (!(Test-Path -LiteralPath $stop)) {
    & (Join-Path $PSHOME 'powershell.exe') -NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned `
        -File $Dashboard -PatchedLive -LogPath $log -StopFile $stop
    if (!(Test-Path -LiteralPath $stop)) { Start-Sleep -Seconds 10 }
}
