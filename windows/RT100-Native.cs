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
    public bool IsReceiver { get; private set; }
    public int? ReceiverBattery { get; private set; }
    public int? BatteryPowerFlag { get; private set; }

    public Rt100Screen(string path)
    {
        IsReceiver = path.IndexOf("vid_3151&pid_4011&mi_02#", StringComparison.OrdinalIgnoreCase) >= 0;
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

    void ReceiverCommand(byte opcode, byte target)
    {
        var packet = new byte[64];
        packet[0] = opcode;
        packet[1] = target;
        Checksum(packet);
        Send(packet);
    }

    byte[] ReceiverStatus(bool waitForReply)
    {
        var timer = Stopwatch.StartNew();
        while (true)
        {
            ReceiverCommand(0xF7, 0);
            Thread.Sleep(30);
            byte[] status = Read();
            // Windows places the report ID before the receiver status bytes.
            // This receiver can leave the prior command checksum at offset 8.
            bool online = status[1] <= 1 && status[4] == 0 &&
                (status[7] == 1 || status[7] == 3) && status[8] != 1 && status[9] == 0;
            if (online && status[waitForReply ? 1 : 6] == 1)
            {
                ReceiverBattery = status[2] <= 100 ? (int?)status[2] : null;
                return status;
            }
            // A sleeping or busy keyboard can keep its radio link while the
            // receiver pauses forwarding. Give it time to resume in place.
            if (timer.ElapsedMilliseconds >= (online && !waitForReply ? 3500 : 600))
                throw new TimeoutException("Receiver status " + BitConverter.ToString(status, 1, 9));
            Thread.Sleep(80);
        }
    }

    void SendKeyboardReport(byte[] packet)
    {
        if (IsReceiver)
        {
            ReceiverStatus(false);
            ReceiverCommand(0xF6, 10);
        }
        Send(packet);
    }

    public uint Identify()
    {
        var packet = new byte[64];
        packet[0] = 0x8F;
        Checksum(packet);
        SendKeyboardReport(packet);
        Thread.Sleep(100);
        if (IsReceiver)
        {
            ReceiverStatus(true);
            ReceiverCommand(0xFC, 0);
            Thread.Sleep(10);
        }
        var reply = Read();
        if (IsReceiver) Thread.Sleep(100);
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

    // The V108 radio clock path can leave a pending flag without an
    // outgoing packet. Reading the panel revision uses a separate queue
    // (UART 55 02 00 27 29). A completed transmission releases that flag.
    // This verifies the panel link, not the contents of the LCD.
    public bool CheckPanelLink()
    {
        if (!IsReceiver) return false;
        var request = new byte[64];
        request[0] = 0xAD;
        Checksum(request);
        SendKeyboardReport(request);
        Thread.Sleep(100);
        try { ReceiverStatus(true); }
        catch (TimeoutException) { return false; }
        ReceiverCommand(0xFC, 0);
        Thread.Sleep(30);
        var reply = Read();
        return reply[1] == 0xAD && reply[2] == 4 && reply[3] == 1;
    }

    public void ShowPatchedMetrics(byte[] telemetry)
    {
        SendKeyboardReport(Rt100System.EncodeDisplayClockReport(telemetry));
    }

    public void ShowPatchedMetrics(byte cpuLoad, byte cpuTemp, byte gpuLoad, byte gpuTemp, byte alerts, bool idle)
    {
        var report = Rt100System.EncodeDisplayClockReport(cpuLoad, cpuTemp, gpuLoad, gpuTemp, alerts);
        // Usage only occupies days 1–13. Mark idle in the same frame.
        if (idle) report[11] += 14;
        SendKeyboardReport(report);
    }

    public int? ReadBatteryPercentage()
    {
        BatteryPowerFlag = null;
        // Ask the keyboard itself, including on radio. The receiver can
        // retain an old percentage while the keyboard is asleep.
        var request = new byte[64];
        request[0] = 0x83;
        Checksum(request);
        SendKeyboardReport(request);
        Thread.Sleep(100);
        if (IsReceiver)
        {
            try { ReceiverStatus(true); }
            catch (TimeoutException) { return null; }
            ReceiverCommand(0xFC, 0);
            Thread.Sleep(30);
        }
        byte[] response = Read();
        if (IsReceiver) Thread.Sleep(100);
        if (response[1] != 0x83) return null;
        BatteryPowerFlag = response[3];
        // V108 can force status 1 in USB mode even with no battery sample.
        // A zero in this state cannot distinguish an empty cell from missing data.
        if (response[3] == 1 && response[2] == 0) return null;
        return response[2] <= 100 ? (int?)response[2] : null;
    }

    public string ShowBatteryState(int? percentage, int? power, int usedTenths, int totalGB)
    {
        if (percentage < 0 || percentage > 100)
            throw new ArgumentOutOfRangeException("percentage");
        // V108 can keep reporting external power even at 100%.
        // Trust the direct keyboard sample, never the receiver cache alone.
        int state = (power == 2 || percentage == 100) ? 100 : power == 1 ? 102 :
            power == 0 ? (percentage ?? 101) : 101;
        int year = 9500 + state;
        var report = new byte[64];
        report[0] = 0x28;
        Checksum(report);
        report[8] = (byte)(year >> 8);
        report[9] = (byte)(year & 255);
        // Encode RAM in the unused calendar and time of the battery frame.
        if (totalGB < 1 || totalGB > 335 || usedTenths < 0)
            totalGB = usedTenths = 0;
        usedTenths = Math.Min(usedTenths, totalGB * 10);
        report[10] = (byte)(1 + totalGB / 28);
        report[11] = (byte)(1 + totalGB % 28);
        report[12] = (byte)(usedTenths / 3600);
        report[13] = (byte)(usedTenths / 60 % 60);
        report[14] = (byte)(usedTenths % 60);
        SendKeyboardReport(report);
        return state == 102 ? "CHARGING" : state == 101 ? "--" : state + "%";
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
    [StructLayout(LayoutKind.Sequential)]
    struct LastInputInfo
    {
        public uint Size;
        public uint Time;
    }

    [DllImport("user32.dll")]
    static extern bool GetLastInputInfo(ref LastInputInfo info);

    // Windows exposes the session's last input timestamp without giving us
    // any keys or pointer data. Unsigned subtraction handles tick wrap.
    public static bool IsIdle()
    {
        var info = new LastInputInfo { Size = (uint)Marshal.SizeOf(typeof(LastInputInfo)) };
        if (!GetLastInputInfo(ref info)) return false;
        uint age = unchecked((uint)Environment.TickCount - info.Time);
        return age >= 120000u && age < 0x80000000u;
    }

    public static byte[] EncodeDisplayClockReport(byte[] telemetry)
    {
        if (telemetry.Length != 9 || telemetry[0] != 'R' ||
            telemetry[1] != 'T' || telemetry[2] != 1)
            throw new ArgumentException("Expected a V104 dashboard telemetry packet.");

        return EncodeDisplayClockReport(telemetry[3], telemetry[4], telemetry[5], telemetry[6], telemetry[7]);
    }

    internal static byte[] EncodeDisplayClockReport(byte cpuLoad, byte cpuTemp,
                                                    byte gpuLoad, byte gpuTemp, byte alerts)
    {
        int thermal = TemperatureIndex(cpuTemp) * 167 + TemperatureIndex(gpuTemp);
        int usage = (UsageIndex(cpuLoad) * 102 + UsageIndex(gpuLoad)) * 102 + UsageIndex(alerts);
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

// PDH groups GPU Engine instances by process. Sum each physical engine
// across processes before choosing the busiest engine (Task Manager).
public sealed class Rt100GpuUsage : IDisposable
{
    [StructLayout(LayoutKind.Sequential)]
    struct Item { public IntPtr Name; public uint Status; public double Value; }

    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    static extern uint PdhOpenQuery(string source, IntPtr data, out IntPtr query);
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    static extern uint PdhAddEnglishCounter(IntPtr query, string path, IntPtr data, out IntPtr counter);
    [DllImport("pdh.dll")]
    static extern uint PdhCollectQueryData(IntPtr query);
    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    static extern uint PdhGetFormattedCounterArray(IntPtr counter, uint format,
        ref uint size, out uint count, IntPtr buffer);
    [DllImport("pdh.dll")]
    static extern uint PdhCloseQuery(IntPtr query);

    IntPtr query, counter;
    public void Prime()
    {
        if (query == IntPtr.Zero) {
            if (PdhOpenQuery(null, IntPtr.Zero, out query) != 0) return;
            if (PdhAddEnglishCounter(query, @"\GPU Engine(*)\Utilization Percentage",
                                     IntPtr.Zero, out counter) != 0) { Dispose(); return; }
        }
        if (PdhCollectQueryData(query) != 0) Dispose();
    }

    // 255 is the panel's missing-usage marker.
    public int Read()
    {
        if (query == IntPtr.Zero || PdhCollectQueryData(query) != 0) return 255;
        const uint asDouble = 0x200, moreData = 0x800007D2;
        uint size = 0, count;
        if (PdhGetFormattedCounterArray(counter, asDouble, ref size, out count, IntPtr.Zero)
            != moreData || size == 0) return 255;
        IntPtr buffer = Marshal.AllocHGlobal(checked((int)size));
        try {
            if (PdhGetFormattedCounterArray(counter, asDouble, ref size, out count, buffer) != 0)
                return 255;
            var totals = new System.Collections.Generic.Dictionary<string,double>();
            int stride = Marshal.SizeOf(typeof(Item));
            double peak = 0;
            for (int i = 0; i < count; i++) {
                Item item = (Item)Marshal.PtrToStructure(IntPtr.Add(buffer, i * stride), typeof(Item));
                if (item.Status > 1 || !(item.Value >= 0)) continue;
                string name = Marshal.PtrToStringUni(item.Name);
                int start = name.IndexOf("luid_", StringComparison.OrdinalIgnoreCase);
                if (start < 0) continue;
                string engine = name.Substring(start).Split('#')[0];
                double sum;
                totals.TryGetValue(engine, out sum);
                totals[engine] = sum + item.Value;
                peak = Math.Max(peak, totals[engine]);
            }
            return totals.Count == 0 ? 255 : (int)Math.Round(Math.Min(100, peak));
        } finally { Marshal.FreeHGlobal(buffer); }
    }

    public void Dispose()
    {
        if (query != IntPtr.Zero) PdhCloseQuery(query);
        query = IntPtr.Zero;
    }
}

public sealed class Rt100Nvidia : IDisposable
{
    [DllImport("nvml.dll", CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    static extern int nvmlInit_v2();

    [DllImport("nvml.dll", CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    static extern int nvmlShutdown();

    [DllImport("nvml.dll", CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    static extern int nvmlDeviceGetHandleByIndex_v2(uint index, out IntPtr device);

    [DllImport("nvml.dll", CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    static extern int nvmlDeviceGetTemperature(IntPtr device, uint sensor, out uint temperature);

    IntPtr device;

    Rt100Nvidia(IntPtr device) { this.device = device; }

    public static Rt100Nvidia TryOpen()
    {
        try
        {
            if (nvmlInit_v2() != 0) return null;
            bool opened = false;
            try
            {
                IntPtr device;
                if (nvmlDeviceGetHandleByIndex_v2(0, out device) != 0 ||
                    device == IntPtr.Zero) return null;
                var reader = new Rt100Nvidia(device);
                if (reader.Read() == null) return null;
                opened = true;
                return reader;
            }
            finally { if (!opened) nvmlShutdown(); }
        }
        catch (DllNotFoundException) { return null; }
        catch (EntryPointNotFoundException) { return null; }
    }

    public int? Read()
    {
        uint temperature;
        if (nvmlDeviceGetTemperature(device, 0, out temperature) != 0 ||
            temperature > 125) return null;
        return (int)temperature;
    }

    public void Dispose()
    {
        if (device == IntPtr.Zero) return;
        device = IntPtr.Zero;
        nvmlShutdown();
    }
}
