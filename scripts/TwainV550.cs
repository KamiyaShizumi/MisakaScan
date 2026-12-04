using System;
using System.Collections.Generic;
using System.IO;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

// The installed Microsoft DSM and Epson data source both use the x86 TWAIN 1.x ABI.
internal sealed partial class TwainV550 : IDisposable
{
    private const ushort Get = 1, GetCurrent = 2, GetFirst = 4, GetNext = 5;
    private const ushort Capability = 1, Identity = 3, Parent = 4, Status = 8;
    private const ushort Success = 0, Failure = 1, EndOfList = 7;
    private readonly Form parent = new Form { ShowInTaskbar = false };
    private readonly Mutex gate = new Mutex(false, @"Local\V550ProjectCapture");
    private readonly IntPtr application = Marshal.AllocHGlobal(156);
    private readonly IntPtr source = Marshal.AllocHGlobal(156);
    private bool locked, managerOpen, sourceOpen;
    private IntPtr manager;
    private DsmEntry dsm;

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate ushort DsmEntry(IntPtr origin, IntPtr destination, uint group,
        ushort argument, ushort message, IntPtr data);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr LoadLibraryExW(string path, IntPtr reserved, uint flags);
    [DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern IntPtr GetProcAddress(IntPtr library, string name);
    [DllImport("kernel32.dll")]
    private static extern bool FreeLibrary(IntPtr library);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GlobalLock(IntPtr handle);
    [DllImport("kernel32.dll")]
    private static extern bool GlobalUnlock(IntPtr handle);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GlobalFree(IntPtr handle);
    [DllImport("kernel32.dll")]
    private static extern UIntPtr GlobalSize(IntPtr handle);

    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            bool capabilitiesOnly = args.Length == 1 && args[0] == "capabilities";
            bool capture = args.Length == 7 && args[0] == "capture";
            if (IntPtr.Size != 4 || !(capabilitiesOnly || capture))
                throw new ArgumentException("Usage: x86 TwainV550.exe capabilities | capture dpi depth x-in y-in width-in height-in");
            using (var scanner = new TwainV550())
            {
                scanner.Open();
                if (capture)
                {
                    int dpi = Int32.Parse(args[1], CultureInfo.InvariantCulture);
                    int depth = Int32.Parse(args[2], CultureInfo.InvariantCulture);
                    scanner.Capture(dpi, depth, Array.ConvertAll(new[] { args[3], args[4], args[5], args[6] },
                        value => Double.Parse(value, CultureInfo.InvariantCulture)));
                    return 0;
                }
                var capabilities = new Dictionary<string, object>();
                foreach (var cap in new[] {
                    new KeyValuePair<string, ushort>("units", 0x0102),
                    new KeyValuePair<string, ushort>("pixel_type", 0x0101),
                    new KeyValuePair<string, ushort>("reported_bit_depth", 0x112b),
                    new KeyValuePair<string, ushort>("x_resolution", 0x1118),
                    new KeyValuePair<string, ushort>("y_resolution", 0x1119),
                    new KeyValuePair<string, ushort>("native_x_resolution", 0x1116),
                    new KeyValuePair<string, ushort>("native_y_resolution", 0x1117),
                    new KeyValuePair<string, ushort>("transfer_mode", 0x0103),
                    new KeyValuePair<string, ushort>("compression", 0x0100),
                    new KeyValuePair<string, ushort>("light_path", 0x111e),
                    new KeyValuePair<string, ushort>("exposure_time", 0x1105)
                })
                    capabilities.Add(cap.Key, new { allowed = scanner.Query(cap.Value, Get),
                        current = scanner.Query(cap.Value, GetCurrent) });
                Console.WriteLine(new JavaScriptSerializer().Serialize(new {
                    process_bits = IntPtr.Size * 8, device = Text(scanner.source, 122),
                    manufacturer = Text(scanner.source, 54), capabilities
                }));
            }
            return 0;
        }
        catch (OperationCanceledException) { return 2; }
        catch (Exception error)
        {
            Console.Error.WriteLine(error.ToString());
            return 1;
        }
    }

    private static string Text(IntPtr address, int offset)
    {
        return Marshal.PtrToStringAnsi(IntPtr.Add(address, offset), 34).Split('\0')[0].TrimEnd();
    }

    private void Open()
    {
        try { locked = gate.WaitOne(0); }
        catch (AbandonedMutexException) { locked = true; }
        if (!locked) throw new InvalidOperationException("Another project capture is active.");
        string path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "twain_32.dll");
        manager = LoadLibraryExW(path, IntPtr.Zero, 0x800);
        if (manager == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        var entry = GetProcAddress(manager, "DSM_Entry");
        if (entry == IntPtr.Zero) throw new EntryPointNotFoundException("DSM_Entry");
        dsm = (DsmEntry)Marshal.GetDelegateForFunctionPointer(entry, typeof(DsmEntry));
        Marshal.Copy(new byte[156], 0, application, 156);
        Marshal.Copy(new byte[156], 0, source, 156);
        Marshal.WriteInt16(application, 4, 1);              // Application version.
        Marshal.WriteInt32(application, 50, 3);             // DG_CONTROL | DG_IMAGE.
        Marshal.WriteInt16(application, 46, 1);             // TWAIN protocol 1.9.
        Marshal.WriteInt16(application, 48, 9);
        Marshal.Copy(System.Text.Encoding.ASCII.GetBytes("Misaka Scan"), 0, IntPtr.Add(application, 122), 11);
        var window = Marshal.AllocHGlobal(IntPtr.Size);
        try
        {
            Marshal.WriteIntPtr(window, parent.Handle);
            Require(Parent, 0x301, window, "Open TWAIN manager");
            managerOpen = true;
        }
        finally { Marshal.FreeHGlobal(window); }

        byte[] chosen = null;
        for (int i = 0; i < 128; i++)
        {
            ushort rc = Call(Identity, i == 0 ? GetFirst : GetNext, source);
            if (rc == EndOfList) break;
            if (rc != Success) throw new InvalidOperationException("TWAIN enumeration returned " + rc);
            string product = Text(source, 122);
            if (product.StartsWith("WIA-", StringComparison.OrdinalIgnoreCase) ||
                product.IndexOf("V550", StringComparison.OrdinalIgnoreCase) < 0 ||
                Text(source, 54).IndexOf("Epson", StringComparison.OrdinalIgnoreCase) < 0)
                continue;
            if (chosen != null) throw new InvalidOperationException("Multiple Epson V550 TWAIN sources match.");
            chosen = new byte[156];
            Marshal.Copy(source, chosen, 0, chosen.Length);
        }
        if (chosen == null) throw new InvalidOperationException("Epson V550 TWAIN source not found.");
        Marshal.Copy(chosen, 0, source, chosen.Length);
        Require(Identity, 0x401, source, "Open Epson V550 data source");
        sourceOpen = true;
    }

    private ushort Call(ushort argument, ushort message, IntPtr data, uint group = 1)
    {
        return dsm(application, sourceOpen && argument != Identity ? source : IntPtr.Zero, group, argument, message, data);
    }

    private void Require(ushort argument, ushort message, IntPtr data, string operation, uint group = 1)
    {
        ushort rc = Call(argument, message, data, group);
        if (rc != Success)
            throw new InvalidOperationException(operation + ": TWRC=" + rc + " TWCC=" + Condition());
    }

    private int Condition()
    {
        var value = Marshal.AllocHGlobal(4);
        try { return Call(Status, Get, value) == Success ? (ushort)Marshal.ReadInt16(value) : -1; }
        finally { Marshal.FreeHGlobal(value); }
    }

    private object Query(ushort id, ushort message)
    {
        var capability = Marshal.AllocHGlobal(8);
        try
        {
            Marshal.WriteInt16(capability, unchecked((short)id));
            Marshal.WriteInt16(capability, 2, 0);
            Marshal.WriteIntPtr(capability, 4, IntPtr.Zero);
            ushort rc = Call(Capability, message, capability);
            var handle = Marshal.ReadIntPtr(capability, 4);
            try
            {
                if (rc != Success) return new { return_code = rc, condition = Condition() };
                if (handle == IntPtr.Zero) throw new InvalidOperationException("TWAIN returned an empty capability.");
                var ptr = GlobalLock(handle);
                if (ptr == IntPtr.Zero) throw new InvalidOperationException("Could not lock the TWAIN capability.");
                try { return Decode(ptr, GlobalSize(handle).ToUInt64(), Marshal.ReadInt16(capability, 2)); }
                finally { GlobalUnlock(handle); }
            }
            finally { if (handle != IntPtr.Zero) GlobalFree(handle); }
        }
        finally { Marshal.FreeHGlobal(capability); }
    }

    private static object Decode(IntPtr data, ulong length, int container)
    {
        if (length < 2) throw new InvalidOperationException("Truncated TWAIN capability.");
        int kind = Marshal.ReadInt16(data);
        int width = kind == 0 || kind == 3 ? 1 : kind == 1 || kind == 4 || kind == 6 ? 2 : 4;
        if (kind < 0 || kind > 7) return new { container, kind };
        if (container == 6 && length >= 22)
            return new { container, kind, min = Number(data, 2, kind), max = Number(data, 6, kind),
                step = Number(data, 10, kind), default_value = Number(data, 14, kind), current = Number(data, 18, kind) };
        if (container == 5 && length >= 6) return new { container, kind, current = Number(data, 2, kind) };
        if ((container == 3 || container == 4) && length >= (ulong)(container == 3 ? 6 : 14))
        {
            int count = Marshal.ReadInt32(data, 2), offset = container == 3 ? 6 : 14;
            if (count < 0 || count > 10000 || (ulong)(offset + width * count) > length)
                throw new InvalidOperationException("Unexpected TWAIN capability list size.");
            var values = new double[count];
            for (int i = 0; i < count; i++) values[i] = Number(data, offset + width * i, kind);
            if (container == 3) return new { container, kind, values };
            return new { container, kind, values, current_index = Marshal.ReadInt32(data, 6),
                default_index = Marshal.ReadInt32(data, 10) };
        }
        throw new InvalidOperationException("Unsupported or truncated TWAIN capability container.");
    }

    private static double Number(IntPtr data, int offset, int kind)
    {
        switch (kind)
        {
            case 0: return unchecked((sbyte)Marshal.ReadByte(data, offset));
            case 1: return Marshal.ReadInt16(data, offset);
            case 2: return Marshal.ReadInt32(data, offset);
            case 3: return Marshal.ReadByte(data, offset);
            case 4:
            case 6: return (ushort)Marshal.ReadInt16(data, offset);
            case 5: return (uint)Marshal.ReadInt32(data, offset);
            case 7: return Marshal.ReadInt16(data, offset) + (ushort)Marshal.ReadInt16(data, offset + 2) / 65536.0;
            default: throw new ArgumentException("Unsupported TWAIN scalar.");
        }
    }

    public void Dispose()
    {
        try
        {
            if (sourceOpen)
            {
                Require(Identity, 0x402, source, "Close Epson V550 data source");
                sourceOpen = false;
            }
        }
        finally
        {
            try
            {
                if (managerOpen)
                {
                    var window = Marshal.AllocHGlobal(IntPtr.Size);
                    try
                    {
                        Marshal.WriteIntPtr(window, parent.Handle);
                        Require(Parent, 0x302, window, "Close TWAIN manager");
                    }
                    finally { Marshal.FreeHGlobal(window); }
                }
            }
            finally
            {
                Marshal.FreeHGlobal(source);
                Marshal.FreeHGlobal(application);
                parent.Dispose();
                if (manager != IntPtr.Zero) FreeLibrary(manager);
                if (locked) gate.ReleaseMutex();
                gate.Dispose();
            }
        }
    }
}
