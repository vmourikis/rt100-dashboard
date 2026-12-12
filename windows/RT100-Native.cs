using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32.SafeHandles;

public sealed class Rt100Screen : IDisposable
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFile(string path, uint access, uint share,
        IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("hid.dll", SetLastError = true)]
    static extern bool HidD_GetPreparsedData(SafeFileHandle device, out IntPtr data);
    [DllImport("hid.dll")]
    static extern bool HidD_FreePreparsedData(IntPtr data);
    [DllImport("hid.dll")]
    static extern int HidP_GetCaps(IntPtr data, [Out] byte[] caps);
    [DllImport("hid.dll", SetLastError = true)]
    static extern bool HidD_SetFeature(SafeFileHandle device, byte[] report, int length);
    [DllImport("hid.dll", SetLastError = true)]
    static extern bool HidD_GetFeature(SafeFileHandle device, [In, Out] byte[] report, int length);

    readonly SafeFileHandle handle;
    public ushort UsagePage { get; private set; }
    public ushort Usage { get; private set; }
    public ushort FeatureLength { get; private set; }

    public Rt100Screen(string path)
    {
        handle = CreateFile(path, 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (handle.IsInvalid) throw new Win32Exception();
        try
        {
            IntPtr data;
            if (!HidD_GetPreparsedData(handle, out data)) throw new Win32Exception();
            try
            {
                var caps = new byte[64];
                if (HidP_GetCaps(data, caps) != 0x110000)
                    throw new InvalidOperationException("Could not read the RT100 HID capabilities.");
                Usage = BitConverter.ToUInt16(caps, 0);
                UsagePage = BitConverter.ToUInt16(caps, 2);
                FeatureLength = BitConverter.ToUInt16(caps, 8);
            }
            finally { HidD_FreePreparsedData(data); }
        }
        catch { handle.Dispose(); throw; }
    }

    void Send(byte[] packet)
    {
        if (UsagePage != 0xFFFF || FeatureLength != 65)
            throw new InvalidOperationException("The selected interface does not support RT100 feature reports.");
        var report = new byte[FeatureLength];
        Buffer.BlockCopy(packet, 0, report, 1, packet.Length);
        if (!HidD_SetFeature(handle, report, report.Length)) throw new Win32Exception();
    }

    byte[] Read()
    {
        var reply = new byte[FeatureLength];
        if (!HidD_GetFeature(handle, reply, reply.Length)) throw new Win32Exception();
        return reply;
    }

    static void Checksum(byte[] packet)
    {
        int sum = 0;
        for (int i = 0; i < 7; i++) sum += packet[i];
        packet[7] = (byte)(255 - (sum & 255));
    }

    public uint Identify()
    {
        var packet = new byte[64];
        packet[0] = 0x8F;
        Checksum(packet);
        Send(packet);
        Thread.Sleep(100);
        var reply = Read();
        if (reply[1] != 0x8F) throw new InvalidOperationException("The keyboard did not return an identification reply.");
        return BitConverter.ToUInt32(reply, 2);
    }

    public void ShowNativeCpu(int usage, int? temperature)
    {
        if (usage < 0 || usage > 100) throw new ArgumentOutOfRangeException("usage");
        if (temperature < 0 || temperature > 99) throw new ArgumentOutOfRangeException("temperature");

        // Stock CPU/temperature fields use the short reports documented by epomaker-controller.
        byte[] cpu = { 0x22, 0, 0, 0, 0, 0, 0, 0xDD, 0x63, 0, 0x7F, 0, 4, 0, 8, 0, (byte)usage };
        Send(cpu);
        if (temperature.HasValue)
        {
            byte[] temp = { 0x2A, 0, 0, 0, 0, 0, 0, 0xD5, (byte)temperature.Value };
            Thread.Sleep(20);
            Send(temp);
        }
    }

    public void ShowPatchedMetrics(byte[] telemetry)
    {
        Send(Rt100System.EncodeDisplayClockReport(telemetry));
    }

    public int? ReadBatteryPercentage()
    {
        var request = new byte[64];
        request[0] = 0x83;
        Checksum(request);
        Send(request);
        Thread.Sleep(100);
        byte[] response = Read();
        return response[1] == 0x83 && response[2] <= 100 ? (int?)response[2] : null;
    }

    public void ShowPatchedBattery(int? percentage)
    {
        if (percentage < 0 || percentage > 100)
            throw new ArgumentOutOfRangeException("percentage");
        int year = 9500 + (percentage ?? 101);
        var report = new byte[64];
        report[0] = 0x28;
        Checksum(report);
        report[8] = (byte)(year >> 8);
        report[9] = (byte)(year & 255);
        report[10] = 1;
        report[11] = 1;
        Send(report);
    }

    // Image format documented by epomaker-controller, with a leading report ID added by Send.
    public void Show(byte[] pixels)
    {
        if (pixels.Length != 162 * 173 * 2) throw new ArgumentException("Expected 162 by 173 RGB565 pixels.");
        byte[] init = { 0xA5, 0, 1, 0, 0xF4, 0xDA, 0, 0x8B, 0, 0, 162, 173 };
        bool ready = false;
        byte[] reply = null;
        for (int attempt = 0; attempt < 10; attempt++)
        {
            Send(init);
            Thread.Sleep(100);
            reply = Read();
            if (reply[1] == 0xA5 && reply[2] == 1) { ready = true; break; }
        }
        if (!ready)
            throw new InvalidOperationException("The RT100 screen did not acknowledge the image upload. Reply: " +
                BitConverter.ToString(reply, 1, 4));
        Thread.Sleep(150);
        var packet = new byte[64];
        packet[0] = 0x25;
        packet[2] = 1;
        var pageClock = new Stopwatch();
        for (int offset = 0; offset < pixels.Length; offset += 56)
        {
            int page = offset / 56;
            int count = Math.Min(56, pixels.Length - offset);
            packet[4] = (byte)page;
            packet[5] = (byte)(page >> 8);
            packet[6] = (byte)count;
            Checksum(packet);
            Array.Clear(packet, 8, 56);
            Buffer.BlockCopy(pixels, offset, packet, 8, count);
            pageClock.Restart();
            Send(packet);
            // The upstream uploader allows at least a millisecond per report.
            while (pageClock.ElapsedTicks < Stopwatch.Frequency / 1000)
                Thread.SpinWait(32);
        }
        Thread.Sleep(500);
    }

    public void Dispose() { handle.Dispose(); }
}

public static class Rt100System
{
    public static byte[] EncodeDisplayClockReport(byte[] telemetry)
    {
        if (telemetry.Length != 9 || telemetry[0] != 'R' ||
            telemetry[1] != 'T' || telemetry[2] != 1)
            throw new ArgumentException("Expected a V104 dashboard telemetry packet.");

        int thermal = TemperatureIndex(telemetry[4]) * 167 + TemperatureIndex(telemetry[6]);
        int usage = (UsageIndex(telemetry[3]) * 102 + UsageIndex(telemetry[5])) * 102 +
                    UsageIndex(telemetry[7]);
        int year = 7000 + thermal / 12;

        // The patched display interprets a reserved calendar range as telemetry.
        var report = new byte[64];
        report[0] = 0x28;
        report[7] = 0xD7;
        report[8] = (byte)(year >> 8);
        report[9] = (byte)(year & 255);
        report[10] = (byte)(1 + thermal % 12);
        report[11] = (byte)(1 + usage / 86400);
        report[12] = (byte)((usage / 3600) % 24);
        report[13] = (byte)((usage / 60) % 60);
        report[14] = (byte)(usage % 60);
        return report;
    }

    static int UsageIndex(byte value)
    {
        if (value == 255) return 101;
        if (value > 100) throw new ArgumentOutOfRangeException("value");
        return value;
    }

    static int TemperatureIndex(byte value)
    {
        if (value == 128) return 166;
        int temperature = value < 128 ? value : value - 256;
        if (temperature < -40 || temperature > 125) throw new ArgumentOutOfRangeException("value");
        return temperature + 40;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct MemoryStatus
    {
        public uint Size, Load;
        public ulong Total, Available, TotalSwap, AvailableSwap, TotalVirtual,
            AvailableVirtual, AvailableExtendedVirtual;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GlobalMemoryStatusEx(ref MemoryStatus status);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

    public static double[] MemoryGiB()
    {
        var status = new MemoryStatus();
        status.Size = (uint)Marshal.SizeOf(typeof(MemoryStatus));
        if (!GlobalMemoryStatusEx(ref status)) throw new Win32Exception();
        const double gib = 1073741824;
        return new[] { (status.Total - status.Available) / gib, status.Total / gib };
    }

    public static long[] CpuTimes()
    {
        long idle, kernel, user;
        if (!GetSystemTimes(out idle, out kernel, out user)) throw new Win32Exception();
        return new[] { idle, kernel + user };
    }
}
