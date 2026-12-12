@echo off
setlocal
set "RT100_DASHBOARD_DIR=%~dp0"
powershell.exe -NoProfile -Command "$base = $env:RT100_DASHBOARD_DIR; $runtime = Join-Path (Split-Path $base.TrimEnd([char]92) -Parent) 'work'; New-Item -ItemType Directory -Force -Path $runtime | Out-Null; $stop = Join-Path $runtime 'rt100-live.stop'; $log = Join-Path $runtime 'rt100-patched-live.log'; $script = Join-Path $base 'RT100-Dashboard.ps1'; if (Test-Path -LiteralPath $stop) { Remove-Item -LiteralPath $stop }; $quote = [char]34; $arguments = '-NoProfile -ExecutionPolicy RemoteSigned -File {0}{1}{0} -PatchedLive -LogPath {0}{2}{0} -StopFile {0}{3}{0}' -f $quote,$script,$log,$stop; Start-Process -FilePath powershell.exe -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden"
if errorlevel 1 pause
