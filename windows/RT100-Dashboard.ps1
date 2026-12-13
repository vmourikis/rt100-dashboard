param(
    [switch]$SendOnce,
    [switch]$NativeOnce,
    [switch]$NativeLive,
    [switch]$PatchedLive,
    [switch]$PreviewOnly,
    [switch]$Live,
    [string]$SensorLibrary,
    [string]$PreviewPath,
    [string]$PacketPath,
    [string]$ClockReportPath,
    [string]$LogPath,
    [string]$StopFile
)

$ErrorActionPreference = 'Stop'
if ($Live) {
    throw 'Automatic RT100 picture uploads are disabled because they interrupt typing.'
}
Add-Type -AssemblyName System.Drawing
Add-Type -Path (Join-Path $PSScriptRoot 'RT100-Native.cs')
if (!$SensorLibrary) {
    $SensorLibrary = Join-Path (Split-Path $PSScriptRoot -Parent) 'work\LibreHardwareMonitor\LibreHardwareMonitorLib.dll'
}

function Open-RT100Screen([switch]$AllowReceiver) {
    $devices = pnputil /enum-devices /connected /class HIDClass
    $collections = @()
    if ($AllowReceiver) {
        $collections += @($devices | Select-String 'HID\\VID_3151&PID_4011&MI_02\\\S+')
    }
    $collections += @($devices | Select-String 'HID\\VID_3151&PID_4015&MI_(?:01&Col05|02)\\\S+')
    $lastError = $null
    foreach ($collection in $collections) {
        $id = $collection.Matches[0].Value
        $path = '\\?\' + $id.Replace('\', '#') + '#{4d1e55b2-f16f-11cf-88cb-001111000030}'
        $candidate = $null
        try {
            $candidate = [Rt100Screen]::new($path)
            if ($candidate.UsagePage -eq 0xFFFF -and $candidate.FeatureLength -eq 65) {
                $identity = $candidate.Identify()
                if ($identity -eq 1379) {
                    $screen = $candidate
                    $candidate = $null
                    return $screen
                }
            }
        } catch { $lastError = $_.Exception.Message }
        finally { if ($candidate) { $candidate.Dispose() } }
    }
    throw "Could not open the RT100 display interface. $lastError"
}

function Draw-Text($graphics, $text, $x, $y, $size, $color) {
    $font = [Drawing.Font]::new('Segoe UI', $size, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
    $brush = [Drawing.SolidBrush]::new([Drawing.ColorTranslator]::FromHtml($color))
    try { $graphics.DrawString($text, $font, $brush, [single]$x, [single]$y) }
    finally { $brush.Dispose(); $font.Dispose() }
}

function New-Dashboard($cpuLoad, $cpuTemp, $gpuLoad, $gpuTemp, $ramUsed, $ramTotal) {
    $bitmap = [Drawing.Bitmap]::new(162, 173)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.TextRenderingHint = 'AntiAliasGridFit'
        $graphics.Clear([Drawing.ColorTranslator]::FromHtml('#111B26'))
        Draw-Text $graphics 'CPU' 8 7 15 '#8FE4BD'
        Draw-Text $graphics 'GPU' 8 59 15 '#8DCBFC'
        Draw-Text $graphics 'RAM' 8 111 15 '#E7CA9D'
        Draw-Text $graphics ("{0:0}%" -f $cpuLoad) 8 24 31 '#F6FBFF'
        Draw-Text $graphics $cpuTemp 87 30 23 '#D6E4EE'
        Draw-Text $graphics ("{0:0}%" -f $gpuLoad) 8 76 31 '#F6FBFF'
        Draw-Text $graphics $gpuTemp 87 82 23 '#D6E4EE'
        Draw-Text $graphics ("{0:0.0} / {1:0.0} GB" -f $ramUsed,$ramTotal) 8 134 22 '#F6FBFF'
        $rule = [Drawing.Pen]::new([Drawing.ColorTranslator]::FromHtml('#334353'))
        try { $graphics.DrawLine($rule, 10, 59, 152, 59); $graphics.DrawLine($rule, 10, 111, 152, 111) }
        finally { $rule.Dispose() }
        return $bitmap
    } finally { $graphics.Dispose() }
}

function Send-Dashboard($screen, $bitmap) {
    $pixels = [byte[]]::new(162 * 173 * 2)
    $index = 0
    for ($x = 0; $x -lt 162; $x++) {
        for ($y = 0; $y -lt 173; $y++) {
            $color = $bitmap.GetPixel($x, $y)
            $rgb = (($color.R -shr 3) -shl 11) -bor (($color.G -shr 2) -shl 5) -bor ($color.B -shr 3)
            $pixels[$index++] = $rgb -shr 8
            $pixels[$index++] = $rgb -band 255
        }
    }
    $screen.Show($pixels)
}

if (@($SendOnce, $PreviewOnly, $NativeOnce, $NativeLive, $PatchedLive).Where({ $_.IsPresent }).Count -ne 1) {
    throw 'Choose -PatchedLive, -NativeLive, -NativeOnce, -SendOnce, or -PreviewOnly.'
}
if (($PacketPath -or $ClockReportPath) -and !$PreviewOnly) {
    throw '-PacketPath and -ClockReportPath require -PreviewOnly.'
}

function Write-Status($message) {
    if ($LogPath) {
        try {
            $line = "{0:HH:mm:ss} {1}" -f (Get-Date),$message
            [IO.File]::AppendAllText($LogPath, $line + [Environment]::NewLine, [Text.Encoding]::UTF8)
        } catch [IO.IOException] {
            Write-Warning "Skipped a dashboard log entry because the file was busy."
        }
    }
    Write-Output $message
}

function Read-CpuTemperature($monitor) {
    if ($monitor) {
        try {
            foreach ($cpu in $monitor.Hardware) {
                $cpu.Update()
                foreach ($sensor in $cpu.Sensors) {
                    if ($sensor.SensorType -eq 'Temperature' -and $sensor.Name -eq 'CPU Package' -and $null -ne $sensor.Value) {
                        return [int][Math]::Round($sensor.Value)
                    }
                }
            }
        } catch { Write-Warning "CPU temperature is unavailable: $($_.Exception.Message)" }
    }
}

function Read-Cpu($monitor) {
    $temperature = Read-CpuTemperature $monitor
    $start = [Rt100System]::CpuTimes()
    Start-Sleep -Milliseconds 500
    $stop = [Rt100System]::CpuTimes()
    $elapsed = $stop[1] - $start[1]
    if ($elapsed -le 0) { throw 'Windows did not return a CPU sampling interval.' }
    $cpuLoad = [Math]::Round([Math]::Min(100, [Math]::Max(0, 100 * (1 - (($stop[0] - $start[0]) / $elapsed)))))
    [pscustomobject]@{ Load = [int]$cpuLoad; Temperature = $temperature }
}

function Read-NvidiaCli {
    $gpu = & nvidia-smi --id=0 --query-gpu=temperature.gpu,utilization.gpu --format=csv,noheader,nounits
    if ($LASTEXITCODE -eq 0 -and $gpu -match '^\s*(\d+)\s*,\s*(\d+)\s*$') {
        return [int]$Matches[2], [int]$Matches[1]
    }
}

function Read-Metrics($monitor) {
    $cpu = Read-Cpu $monitor
    $degree = [char]0x00B0
    $cpuTemperature = '--'
    if ($null -ne $cpu.Temperature) { $cpuTemperature = '{0}{1}C' -f $cpu.Temperature,$degree }
    $ram = [Rt100System]::MemoryGiB()
    $gpu = Read-NvidiaCli
    if (!$gpu) {
        throw 'NVIDIA did not return GPU temperature and usage.'
    }
    [pscustomobject]@{
        CpuLoad = $cpu.Load
        CpuTemperature = $cpuTemperature
        GpuLoad = $gpu[0]
        GpuTemperature = '{0}{1}C' -f $gpu[1],$degree
        RamLoad = [int][Math]::Round(100 * $ram[0] / $ram[1])
        RamUsed = [Math]::Round($ram[0], 1)
        RamTotal = [Math]::Round($ram[1], 1)
    }
}

function Send-LiveMetrics($screen, $monitor) {
    $nvidia = [Rt100Nvidia]::TryOpen()
    try {
        $gpuSource = if ($nvidia) { 'NVML' } else { 'nvidia-smi' }
        $transport = if ($screen.IsReceiver) { '2.4 GHz receiver' } else { 'wired USB' }
        $interval = if ($screen.IsReceiver) { 500 } else { 100 }
        Write-Status "Live metrics started with $gpuSource over $transport. CPU updates use a one-second average."
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $previousCpu = [Rt100System]::CpuTimes()
        $windowStart = $previousCpu
        $previousTemp = Read-CpuTemperature $monitor
        $cpuLoad = 255
        $cpuTemp = $null
        $gpu = $null
        $battery = $null
        $lastReceiverBattery = $null
        $earliestBattery = 0.0
        $nextBattery = $nextGpu = $nextLog = 0.0
        $nextCpu = 500.0
        $lastFrame = -1L
        $lastSend = -1000.0
        $nextRadioSend = 0.0
        $nextLinkCheck = 0.0
        $panelReplies = $panelChecks = 0
        $reportStart = 0.0
        $samples = $reports = 0

        while (!$StopFile -or !(Test-Path -LiteralPath $StopFile)) {
            $started = $clock.Elapsed.TotalMilliseconds
            $nextSample = $started + $interval
            if ($started -ge $nextCpu) {
                $cpu = [Rt100System]::CpuTimes()
                $elapsed = $cpu[1] - $windowStart[1]
                if ($elapsed -gt 0) {
                    $load = 100 * (1 - (($cpu[0] - $windowStart[0]) / $elapsed))
                    $cpuLoad = [int][Math]::Round([Math]::Min(100, [Math]::Max(0, $load)))
                }
                $windowStart = $previousCpu
                $previousCpu = $cpu
                $currentTemp = Read-CpuTemperature $monitor
                $cpuTemp = $currentTemp
                if ($null -ne $previousTemp -and $null -ne $currentTemp) {
                    $cpuTemp = [int][Math]::Round(($previousTemp + $currentTemp) / 2.0)
                }
                $previousTemp = $currentTemp
                $nextCpu = $started + 500
            }
            if ($started -ge $nextGpu) {
                if ($nvidia) {
                    $gpu = $nvidia.Read()
                    $nextGpu = $started + 100
                } else {
                    $gpu = Read-NvidiaCli
                    $nextGpu = $started + 1000
                }
            }
            $ram = [Rt100System]::MemoryGiB()
            $ramLoad = [int][Math]::Round(100 * $ram[0] / $ram[1])
            $cpuByte = if ($null -ne $cpuTemp -and $cpuTemp -ge -40 -and $cpuTemp -le 125) { $cpuTemp -band 255 } else { 128 }
            $gpuLoad = if ($gpu) { $gpu[0] } else { 255 }
            $gpuTemp = if ($gpu) { $gpu[1] } else { 128 }
            $frame = $cpuLoad + ($cpuByte -shl 8) + ($gpuLoad -shl 16) +
                ([long]$gpuTemp -shl 24) + ([long]$ramLoad -shl 32)
            $samples++

            # Every screen update already reads the receiver's status. Use a
            # change as a hint to verify the new value directly, without
            # waiting for the periodic check or trusting a cached reading.
            $changed = $screen.IsReceiver -and $null -ne $screen.ReceiverBattery -and
                $screen.ReceiverBattery -ne $lastReceiverBattery
            if ($screen.IsReceiver -and $started -lt $nextRadioSend) {
                # Check the panel in an unused half-second slot. Leave
                # room on either side for radio and UART replies.
                if ($started -ge $nextLinkCheck -and $nextRadioSend - $started -ge 300) {
                    $panelChecks++
                    if ($screen.CheckPanelLink()) {
                        $panelReplies++
                        if ($panelChecks -eq 1) { Write-Status 'V104 panel replied over 2.4 GHz' }
                    } else {
                        Write-Status 'No valid V104 reply. Retrying at the next link check.'
                    }
                    $nextLinkCheck = $started + 3000
                    $nextSample = [Math]::Max($nextSample, $clock.Elapsed.TotalMilliseconds + 200)
                }
            } elseif ($started -ge $nextBattery -or ($changed -and $started -ge $earliestBattery)) {
                $direct = $screen.ReadBatteryPercentage()
                $power = $screen.BatteryPowerFlag
                # ShowPatchedBattery polls the receiver again before sending.
                # Keep the sample that was paired with the keyboard reply.
                $lastReceiverBattery = $screen.ReceiverBattery
                $battery = $direct
                $source = 'keyboard'
                if ($screen.IsReceiver -and $power -in 1,2 -and
                    $lastReceiverBattery -gt 0 -and $lastReceiverBattery -le 100) {
                    $battery = $lastReceiverBattery
                    $source = 'receiver'
                }
                $screen.ShowPatchedBattery($battery)
                $nextRadioSend = $started + 1000
                $earliestBattery = $clock.Elapsed.TotalMilliseconds + 2000
                if ($screen.IsReceiver -and $null -ne $battery) {
                    Write-Status "Battery keyboard=$direct | receiver=$lastReceiverBattery | power=$power | source=$source | submitted=$battery% (display unconfirmed) | V104 replies=$panelReplies/$panelChecks"
                }
                $retryBattery = $screen.IsReceiver -and $null -eq $battery
                if ($retryBattery) { Write-Status "Receiver battery unavailable, retrying in 5 seconds" }
                $nextBattery = $clock.Elapsed.TotalMilliseconds + $(if ($retryBattery) { 5000 } else { 15000 })
                # The two kinds of clock reports share one keyboard transmit buffer.
                $nextSample = $clock.Elapsed.TotalMilliseconds + $interval
            } elseif ($cpuLoad -ne 255 -and ($frame -ne $lastFrame -or $started - $lastSend -ge 1000)) {
                $screen.ShowPatchedMetrics($cpuLoad, $cpuByte, $gpuLoad, $gpuTemp, $ramLoad)
                $nextRadioSend = $started + 1000
                $lastFrame = $frame
                $lastSend = $started
                $reports++
            }
            if ($started -ge $nextLog -and $reports -gt 0) {
                $batteryLabel = if ($null -eq $battery) { '--' } else { "$battery%" }
                $cpuTempLabel = if ($cpuByte -eq 128) { '--' } else { "$cpuTemp$([char]0x00B0)C" }
                $gpuLabel = if ($gpu) { "$gpuLoad% $gpuTemp$([char]0x00B0)C" } else { '--' }
                $rate = if ($nextLog -gt 0) { ' | {0:F1} samples/s, {1:F1} reports/s' -f (1000 * $samples / ($started - $reportStart)), (1000 * $reports / ($started - $reportStart)) } else { '' }
                Write-Status "BAT $batteryLabel | CPU $cpuLoad% $cpuTempLabel | GPU $gpuLabel | RAM $ramLoad%$rate"
                $reportStart = $started
                $nextLog = $started + 2500
                $samples = $reports = 0
            }
            $delay = [int][Math]::Ceiling($nextSample - $clock.Elapsed.TotalMilliseconds)
            if ($delay -gt 0) { [Threading.Thread]::Sleep($delay) }
        }
    } finally { if ($nvidia) { $nvidia.Dispose() } }
}

function ConvertTo-FirmwareTemperature([string]$reading) {
    if ($reading -match '^(-?\d+)\u00b0C$') {
        $temperature = [int]$Matches[1]
        if ($temperature -ge -40 -and $temperature -le 125) { return ($temperature -band 255) }
    }
    return 128
}

function New-FirmwarePacket($metrics) {
    $cpuTemperature = ConvertTo-FirmwareTemperature $metrics.CpuTemperature
    $gpuTemperature = ConvertTo-FirmwareTemperature $metrics.GpuTemperature
    $packet = [byte[]]@(0x52, 0x54, 1, $metrics.CpuLoad, $cpuTemperature,
        $metrics.GpuLoad, $gpuTemperature, $metrics.RamLoad, 0)
    $crc = 0
    foreach ($value in $packet[0..7]) {
        $crc = $crc -bxor $value
        for ($bit = 0; $bit -lt 8; $bit++) {
            $high = $crc -band 128
            $crc = ($crc -shl 1) -band 255
            if ($high) { $crc = $crc -bxor 7 }
        }
    }
    $packet[8] = $crc
    return ,$packet
}

$monitor = $null
$mutex = $null
$locked = $false
try {
    if (!$PreviewOnly) {
        $mutex = [System.Threading.Mutex]::new($false, 'Local\RT100Dashboard1379')
        try { $locked = $mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { throw 'The dashboard is already updating this RT100.' }
    }
    if (Test-Path -LiteralPath $SensorLibrary) {
        try {
            Add-Type -Path $SensorLibrary
            $monitor = [LibreHardwareMonitor.Hardware.Computer]::new()
            $monitor.IsCpuEnabled = $true
            $monitor.Open()
        } catch { Write-Warning "CPU temperature is unavailable: $($_.Exception.Message)" }
    }
    if ($PatchedLive) {
        $screen = Open-RT100Screen -AllowReceiver
        try { Send-LiveMetrics $screen $monitor }
        finally { $screen.Dispose() }
        return
    }
    if ($NativeOnce -or $NativeLive) {
        $screen = Open-RT100Screen
        try {
            $lastReading = $null
            do {
                if ($StopFile -and (Test-Path -LiteralPath $StopFile)) { break }
                $cpu = Read-Cpu $monitor
                $temperature = $cpu.Temperature
                if ($null -ne $temperature -and ($temperature -lt 0 -or $temperature -gt 99)) {
                    $temperature = $null
                }
                $reading = "CPU $($cpu.Load)%"
                if ($null -ne $temperature) {
                    $reading += (' and {0}{1}C' -f $temperature,[char]0x00B0)
                }
                if ($reading -ne $lastReading) {
                    $screen.ShowNativeCpu($cpu.Load, $temperature)
                    Write-Status "Sent to stock fields: $reading"
                    $lastReading = $reading
                }
                if ($NativeLive) { Start-Sleep -Seconds 4 }
            } while ($NativeLive)
        } finally { $screen.Dispose() }
        return
    }
    $metrics = Read-Metrics $monitor
    if ($PacketPath -or $ClockReportPath) {
        $packet = New-FirmwarePacket $metrics
        if ($PacketPath) {
            $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PacketPath)
            [IO.File]::WriteAllBytes($path, $packet)
        }
        if ($ClockReportPath) {
            $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ClockReportPath)
            [IO.File]::WriteAllBytes($path, [Rt100System]::EncodeDisplayClockReport($packet))
        }
    }
    $bitmap = New-Dashboard $metrics.CpuLoad $metrics.CpuTemperature $metrics.GpuLoad $metrics.GpuTemperature $metrics.RamUsed $metrics.RamTotal
    $screen = $null
    try {
        if ($PreviewPath) { $bitmap.Save($PreviewPath, [Drawing.Imaging.ImageFormat]::Png) }
        if (!$PreviewOnly) { $screen = Open-RT100Screen; Send-Dashboard $screen $bitmap }
        Write-Status ('CPU {0:0}% {1} | GPU {2}% {3} | RAM {4:0.0}/{5:0.0} GB' -f
            $metrics.CpuLoad,$metrics.CpuTemperature,$metrics.GpuLoad,$metrics.GpuTemperature,$metrics.RamUsed,$metrics.RamTotal)
    } finally {
        if ($screen) { $screen.Dispose() }
        $bitmap.Dispose()
    }
} catch {
    Write-Status ("Dashboard stopped. " + $_.Exception.Message)
    throw
} finally {
    if ($monitor) { $monitor.Close() }
    if ($locked) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
