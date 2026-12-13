param([switch]$Apply, [switch]$ReadBattery, [string]$ImagePath)

$ErrorActionPreference = 'Stop'
$out = $PSScriptRoot
$source = Get-Content -LiteralPath (Join-Path $out 'RT100-Native.cs') -Raw
$methods = @'
    byte[] DisplayCommand(byte opcode, params byte[] data)
    {
        var report = new byte[64];
        report[0] = opcode;
        Buffer.BlockCopy(data, 0, report, 1, data.Length);
        Checksum(report);
        return report;
    }

    public byte[] ReadIdentityReport()
    {
        Send(DisplayCommand(0x8F));
        Thread.Sleep(100);
        return Read();
    }

    public byte[] ReadRevisionReport()
    {
        Send(DisplayCommand(0x80));
        Thread.Sleep(100);
        return Read();
    }

    public byte[] ReadBatteryReport()
    {
        Send(DisplayCommand(0x83));
        Thread.Sleep(100);
        return Read();
    }

    public byte[] ReadPanelRevision()
    {
        Send(DisplayCommand(0xAD));
        Thread.Sleep(250);
        return Read();
    }

    public void ApplyV104Display(string path)
    {
        var image = System.IO.File.ReadAllBytes(path);
        string digest;
        using (var sha = System.Security.Cryptography.SHA256.Create())
            digest = BitConverter.ToString(sha.ComputeHash(image)).Replace("-", "");
        if (image.Length != 101276 || digest != "96DB872754D21FA264BE2E899FF64EF8F53AE798F2169C4A387632652B01524B")
            throw new InvalidOperationException("The selected file is not the verified V104 display candidate.");
        if (UsagePage != 0xFFFF || Usage != 2 || FeatureLength != 65 || Identify() != 1379)
            throw new InvalidOperationException("The connected device is not the expected wired RT100.");

        const int offset = 65536;
        int pages = (image.Length - offset + 63) / 64;
        var reports = new byte[pages][];
        uint sum = 0;
        for (int page = 0; page < pages; page++)
        {
            var report = new byte[64];
            for (int i = 0; i < report.Length; i++)
            {
                int index = offset + page * 64 + i;
                report[i] = index < image.Length ? image[index] : (byte)255;
                sum += report[i];
            }
            reports[page] = report;
        }
        if (pages != 559 || sum != 0x2C6563)
            throw new InvalidOperationException("The page stream differs from the emulated transfer.");

        Console.WriteLine("Requesting detachable display boot.");
        Send(DisplayCommand(0x30, 0x55, 0xAA, 0x55, 0xAA));
        Thread.Sleep(250);
        bool ready = false;
        for (int attempt = 0; attempt < 30; attempt++)
        {
            Send(DisplayCommand(0xB0));
            Thread.Sleep(150);
            byte[] reply = Read();
            if (reply[1] == 0xB0 && reply[2] == 1) { ready = true; break; }
        }
        if (!ready) throw new InvalidOperationException("The detachable display bootloader did not report ready.");

        Console.WriteLine("The detachable display is ready. Sending {0} pages.", pages);
        Send(DisplayCommand(0x31, BitConverter.GetBytes((ushort)pages)));
        Thread.Sleep(100);
        // All SET reports are firmware data until the keyboard consumes the
        // complete page count. Keep other command writes out of this interval.
        foreach (byte[] report in reports)
        {
            Send(report);
            Thread.Sleep(25);
        }
        Thread.Sleep(150);
        Send(DisplayCommand(0xB1, BitConverter.GetBytes(sum)));
        for (int attempt = 0; attempt < 14; attempt++)
        {
            Thread.Sleep(110);
            byte[] reply = Read();
            if (reply[1] != 0xB1) continue;
            if (reply[2] == 0x55)
            {
                Console.WriteLine("The detachable display acknowledged checksum and readback.");
                return;
            }
            if (reply[2] == 0xAA)
                throw new InvalidOperationException("The detachable display reported a checksum or readback failure.");
        }
        throw new InvalidOperationException("No detachable display verification reply was returned.");
    }

'@
$source = $source.Replace('    public void ShowNativeCpu', $methods + '    public void ShowNativeCpu')
Add-Type -TypeDefinition $source
$pathPattern = 'HID\\VID_3151&PID_4015&MI_02\\\S+'
$collections = @(pnputil /enum-devices /connected /class HIDClass | Select-String $pathPattern)
if ($collections.Count -ne 1) { throw 'Expected one wired RT100 vendor HID collection.' }
$id = $collections[0].Matches[0].Value
$path = '\\?\' + $id.Replace('\', '#') + '#{4d1e55b2-f16f-11cf-88cb-001111000030}'
$mutex = [System.Threading.Mutex]::new($false, 'Local\RT100Dashboard1379')
$locked = $false
try {
    try { $locked = $mutex.WaitOne(0) }
    catch [System.Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw 'Another RT100 dashboard process has the device.' }
    if (Get-Process | Where-Object ProcessName -Match 'iot_driver|royuan|epomaker') {
        throw 'The vendor keyboard utility is running.'
    }
    $screen = [Rt100Screen]::new($path)
    try {
        $identity = $screen.ReadIdentityReport()
        if ($screen.UsagePage -ne 0xFFFF -or $screen.Usage -ne 2 -or $screen.FeatureLength -ne 65 -or
            $identity[1] -ne 0x8F -or [BitConverter]::ToUInt32($identity, 2) -ne 1379) {
            throw 'The connected device is not the expected wired RT100.'
        }
        Write-Output ("Identity report " + [BitConverter]::ToString($identity, 1, 24))
        $revision = $screen.ReadRevisionReport()
        Write-Output ("Revision report " + [BitConverter]::ToString($revision, 1, 16))
        if ($ReadBattery) {
            Write-Output ("Battery report " + [BitConverter]::ToString($screen.ReadBatteryReport(), 1, 8))
        }
        if ($Apply) {
            if ([BitConverter]::ToString($identity, 1, 5) -ne '8F-63-05-00-00' -or
                [BitConverter]::ToString($revision, 1, 3) -ne '80-08-01') {
                throw 'The wired RT100 reports a different firmware identity.'
            }
            if (!$ImagePath) { throw 'Specify the verified firmware candidate with -ImagePath.' }
            $panel = $screen.ReadPanelRevision()
            Write-Output ("Panel revision " + [BitConverter]::ToString($panel, 1, 3))
            if ([BitConverter]::ToString($panel, 1, 3) -ne 'AD-04-01') {
                throw 'Expected an attached V104 panel.'
            }
            $screen.ApplyV104Display((Resolve-Path -LiteralPath $ImagePath).Path)
            Start-Sleep -Seconds 2
            if ($screen.Identify() -ne 1379) { throw 'The normal USB keyboard interface did not answer after the screen transfer.' }
            Write-Output 'The keyboard still responds on its normal USB interface.'
        }
    } finally { $screen.Dispose() }
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
