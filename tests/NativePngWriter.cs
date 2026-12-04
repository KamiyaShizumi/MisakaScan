using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

// Replays Epson's FFmt dispatch and save-format combo with synthetic scan bands.
internal static class NativePngWriter
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr LoadLibraryExW(string path, IntPtr reserved, int flags);
    [DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern IntPtr GetProcAddress(IntPtr module, string name);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr CreateWindowExA(int extended, string name, string text, int style,
        int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr args);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern bool DestroyWindow(IntPtr window);

    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate int CallFormat(IntPtr owner, int operation, IntPtr context, IntPtr argument);
    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate int EnumerateFormats(IntPtr owner);

    [STAThread]
    private static int Main(string[] args)
    {
        bool legacy = args.Length == 4 && args[3] == "--expect-0.8.0-failure";
        bool compact = args.Length == 4 && args[3] == "--compact";
        if (IntPtr.Size != 4 || !(args.Length == 3 || legacy || compact))
            throw new ArgumentException("Pass the x86 Esui.dll, output directory, and sRGB profile.");
        string uiPath = Path.GetFullPath(args[0]);
        IntPtr ui = LoadLibraryExW(uiPath, IntPtr.Zero, 0x100 | 0x800);
        IntPtr png = LoadLibraryExW(Path.Combine(Path.GetDirectoryName(uiPath), "FFmt", "EpPng.dll"),
            IntPtr.Zero, 0x100 | 0x800);
        Require(ui != IntPtr.Zero && png != IntPtr.Zero, "Windows could not load the packaged DLLs.");
        Require(GetProcAddress(png, "EPScanEntry") != IntPtr.Zero, "The PNG module must export EPScanEntry.");
        var invoke = (CallFormat)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(ui, 0x2cc90), typeof(CallFormat));
        var count = (EnumerateFormats)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(ui, 0x2d8f0), typeof(EnumerateFormats));
        var populate = (EnumerateFormats)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(ui, 0x30aa0), typeof(EnumerateFormats));
        var preflight = (EnumerateFormats)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(ui, 0x2de00), typeof(EnumerateFormats));
        var owner = Zeroed(0x1000);
        var context = IntPtr.Add(owner, 0x554);
        var output = Zeroed(0x648);
        var info = Zeroed(0x54c);
        var size = Zeroed(40);
        IntPtr profile = Marshal.StringToHGlobalAnsi(Path.GetFullPath(args[2]));
        try
        {
            Marshal.WriteIntPtr(owner, 4, png);
            Require(count(owner) == (compact ? 5 : 1), "Unexpected FFmt discovery count.");
            Marshal.WriteIntPtr(context, 0x420, output);
            Marshal.WriteIntPtr(context, 0x30c, IntPtr.Add(ui, 0x2d570));
            Require(invoke(owner, 0, context, IntPtr.Zero) == 0, "Format description failed.");
            Require(Marshal.PtrToStringAnsi(IntPtr.Add(context, 0x40)) == "PNG (*.png)" &&
                Marshal.PtrToStringAnsi(IntPtr.Add(output, 0x104)) == "png" &&
                Marshal.ReadInt32(ui, 0x11bd8c) == 1, "Format label, extension, or page policy is incorrect.");
            CheckCombo(ui, populate, owner, context, output);
            CheckPreflight(preflight, owner, output, info, args[1], legacy);
            if (legacy) return 0;
            foreach (int bits in new[] {1, 8, 16, 24, 48})
                Replay(owner, invoke, context, output, info, size, profile, args[1], bits, 0);
            Replay(owner, invoke, context, output, info, size, profile, args[1], 24, 1);
            Replay(owner, invoke, context, output, info, size, profile, args[1], 16, 2);
            Replay(owner, invoke, context, output, info, size, profile, args[1], 24, 3);
            Require(Directory.GetFiles(args[1], ".misaka-*.tmp").Length == 0, "A temporary PNG was left behind.");
            Console.WriteLine("FFmt discovery, type dropdown, preflight, scan replay, cancellation and rollback passed.");
            return 0;
        }
        finally
        {
            invoke(owner, 7, context, IntPtr.Zero);
            foreach (IntPtr pointer in new[] { profile, size, info, output, owner }) Marshal.FreeHGlobal(pointer);
        }
    }

    private static void CheckPreflight(EnumerateFormats preflight, IntPtr owner, IntPtr output,
        IntPtr info, string directory, bool legacy)
    {
        IntPtr missingProfile = Marshal.StringToHGlobalAnsi(Path.Combine(directory, "missing.icm"));
        try
        {
            Marshal.WriteIntPtr(output, 0x10c, info);
            Marshal.WriteInt32(info, 8, 319);
            Marshal.WriteInt32(info, 12, 143);
            Marshal.WriteInt32(info, 0x10, 3);
            Marshal.WriteInt32(info, 0x24, 24);
            Marshal.WriteInt32(info, 0x2c, 2);
            Marshal.WriteByte(output, 0x116, 1);
            Marshal.WriteIntPtr(output, 0x118, missingProfile);
            int status = preflight(owner) & 0xffff;
            Require(status == (legacy ? 0xcd : 0), "Unexpected preflight status for a missing optional ICC profile.");
            if (!legacy)
                Require(Marshal.ReadInt64(owner, 0xef8) == 0 && Marshal.ReadInt64(owner, 0xf00) > 0,
                    "Preflight must reserve space only on the output drive.");

            Marshal.WriteByte(output, 0x116, 0);
            Marshal.WriteInt32(info, 12, -1);
            status = preflight(owner) & 0xffff;
            Require(status == (legacy ? 0xd1 : 0), "Unexpected preflight status for deferred geometry.");
            if (!legacy)
                Require(Marshal.ReadInt64(owner, 0xf00) == 0, "Deferred geometry left a stale estimate.");
            Console.WriteLine(legacy ? "0.8.0 reproduced 0xCD and 0xD1 at Esui preflight."
                : "Epson preflight accepted a missing optional ICC profile and deferred geometry.");
        }
        finally
        {
            Marshal.WriteIntPtr(output, 0x118, IntPtr.Zero);
            Marshal.FreeHGlobal(missingProfile);
        }
    }

    private static void CheckCombo(IntPtr ui, EnumerateFormats populate, IntPtr owner, IntPtr context, IntPtr output)
    {
        IntPtr row = Zeroed(0x648), dialog = Zeroed(0x600);
        using (var window = new Form { Text = "File Save Settings" })
        {
            IntPtr combo = CreateWindowExA(0, "COMBOBOX", "", 0x40000003,
                0, 0, 180, 150, window.Handle, new IntPtr(0x454), IntPtr.Zero, IntPtr.Zero);
            Require(combo != IntPtr.Zero, "Could not create the native format dropdown.");
            IntPtr previous = Marshal.ReadIntPtr(ui, 0x11c074);
            try
            {
                var metadata = new byte[0x424];
                Marshal.Copy(context, metadata, 0, metadata.Length);
                Marshal.Copy(metadata, 0, IntPtr.Add(row, 0x104), metadata.Length);
                var extension = Encoding.ASCII.GetBytes(Marshal.PtrToStringAnsi(IntPtr.Add(output, 0x104)) + "\0");
                Marshal.Copy(extension, 0, IntPtr.Add(row, 0x628), extension.Length);
                Marshal.WriteIntPtr(owner, 0x10, row);
                Marshal.WriteInt32(owner, 0x18, 1);
                Marshal.WriteIntPtr(ui, 0x11c074, owner);
                Marshal.WriteIntPtr(dialog, 0x0c, window.Handle);
                Require(populate(dialog) == 1, "Epson's File Save Settings did not populate the dropdown.");
                var text = new StringBuilder(128);
                SendMessageA(combo, 0x148, IntPtr.Zero, text);
                Require(text.ToString() == "PNG (*.png)", "The dropdown label is incorrect.");
            }
            finally
            {
                Marshal.WriteIntPtr(ui, 0x11c074, previous);
                Marshal.WriteIntPtr(owner, 0x10, IntPtr.Zero);
                Marshal.WriteInt32(owner, 0x18, 0);
                DestroyWindow(combo);
                Marshal.FreeHGlobal(dialog);
                Marshal.FreeHGlobal(row);
            }
        }
    }

    [DllImport("user32.dll", CharSet = CharSet.Ansi, ExactSpelling = true)]
    private static extern IntPtr SendMessageA(IntPtr window, int message, IntPtr index, StringBuilder text);

    private static void Replay(IntPtr owner, CallFormat call, IntPtr context, IntPtr output, IntPtr info,
        IntPtr size, IntPtr profile, string directory, int bits, int scenario)
    {
        const int width = 319, height = 143;
        string path = Path.GetFullPath(Path.Combine(directory, String.Format("png-{0}-{1}.png", bits, scenario)));
        if (scenario == 2) File.WriteAllText(path, "existing image");
        if (scenario == 3) Directory.CreateDirectory(path);
        byte[] name = Encoding.Default.GetBytes(path + "\0");
        Require(name.Length <= 260, "Use a short local replay path.");
        Marshal.Copy(name, 0, output, name.Length);
        Marshal.WriteIntPtr(output, 0x10c, info);
        Marshal.WriteInt32(info, 0, 300);
        Marshal.WriteInt32(info, 4, 600);
        Marshal.WriteInt32(info, 8, width);
        Marshal.WriteInt32(info, 12, height);
        Marshal.WriteInt32(info, 0x10, bits >= 24 ? 3 : 1);
        Marshal.WriteInt32(info, 0x24, bits);
        Marshal.WriteInt32(info, 0x2c, bits >= 24 ? 2 : bits == 1 ? 0 : 1);
        Marshal.WriteByte(output, 0x116, (byte)(bits >= 24 ? 1 : 0));
        Marshal.WriteIntPtr(output, 0x118, profile);
        Require(call(owner, 9, context, size) == 0 && Marshal.ReadInt64(size, 16) > 0, "Preflight failed.");
        Require(call(owner, 2, context, IntPtr.Zero) == 0, "Scan geometry failed.");
        Require(call(owner, 4, context, IntPtr.Zero) == 0, "PNG stream initialization failed.");
        Require(call(owner, 3, context, IntPtr.Zero) == 0, "Palette phase failed.");
        int rowBytes = (width * bits + 7) / 8, stride = (rowBytes + 3) & ~3;
        var pixels = Marshal.AllocHGlobal(stride * 11);
        var band = new byte[stride * 11];
        var random = new Random(1234 + bits);
        try
        {
            Marshal.WriteInt32(info, 4, stride);
            Marshal.WriteIntPtr(info, 0x1c, pixels);
            using (var expected = new MemoryStream())
            {
                for (int y = 0; y < (scenario == 1 || scenario == 2 ? 11 : height); y += 11)
                {
                    int rows = Math.Min(11, height - y);
                    random.NextBytes(band);
                    for (int i = 0; i < rows; i++) expected.Write(band, i * stride, rowBytes);
                    Marshal.Copy(band, 0, pixels, band.Length);
                    Marshal.WriteInt32(info, 12, rows);
                    Require(call(owner, 5, context, IntPtr.Zero) == 0, "PNG band failed.");
                }
                if (scenario == 0)
                {
                    Require(call(owner, 6, context, IntPtr.Zero) == 0, "PNG finalization failed.");
                    File.WriteAllBytes(path + ".raw", expected.ToArray());
                }
                if (scenario == 2 || scenario == 3)
                    Require((call(owner, 6, context, IntPtr.Zero) & 0xffff) == 0xcd, "The failed write succeeded.");
                Require(call(owner, 7, context, IntPtr.Zero) == 0, "PNG cleanup failed.");
                if (scenario == 1) Require(!File.Exists(path), "Cancellation created a partial image.");
                if (scenario == 2) Require(File.ReadAllText(path) == "existing image", "Failure replaced the existing image.");
                if (scenario == 3) Require(Directory.Exists(path), "Failure removed the existing directory.");
            }
        }
        finally { Marshal.FreeHGlobal(pixels); }
    }

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    private static IntPtr Zeroed(int count)
    {
        IntPtr result = Marshal.AllocHGlobal(count);
        Marshal.Copy(new byte[count], 0, result, count);
        return result;
    }
}
