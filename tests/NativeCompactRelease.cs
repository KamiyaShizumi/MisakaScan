using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

internal static class NativeCompactRelease
{
    private const int FormatStride = 0x648;
    private const int ComboCount = 0x146, ComboSelection = 0x147, ComboText = 0x148;
    private static readonly string[] Encoders = { "Eptif.dll", "EpBmp.dll", "EpPng.dll", "Epjpg.dll", "EpPdf.dll" };
    private static readonly string[] Labels = { "TIFF (*.tif)", "BITMAP (*.bmp)", "PNG (*.png)", "JPEG (*.jpg)", "PDF (*.pdf)" };
    private static readonly string[] Flowers = {
        "01-rose", "02-lily", "03-tulip", "04-sunflower", "05-hydrangea", "06-orchid",
        "07-lotus", "08-poppy", "09-dahlia", "10-lily-of-the-valley", "11-cherry-blossom"
    };

    [DllImport("kernel32.dll")]
    private static extern uint SetErrorMode(uint mode);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr LoadLibraryExW(string path, IntPtr reserved, uint flags);
    [DllImport("kernel32.dll")]
    private static extern bool FreeLibrary(IntPtr library);
    [DllImport("kernel32.dll")]
    private static extern uint GetTickCount();
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool VirtualProtect(IntPtr address, UIntPtr size, int access, out int previous);
    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr bitmap);
    [DllImport("user32.dll", CharSet = CharSet.Ansi, ExactSpelling = true)]
    private static extern IntPtr CreateWindowExA(int extended, string name, string text, int style,
        int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr args);
    [DllImport("user32.dll", CharSet = CharSet.Ansi, ExactSpelling = true)]
    private static extern IntPtr SendMessageA(IntPtr window, int msg, IntPtr row, StringBuilder text);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern bool PostMessageW(IntPtr window, int message, IntPtr wParam, IntPtr lParam);

    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate int FormatOperation(IntPtr self);
    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate void WaitForSplash(IntPtr self);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate IntPtr LoadBitmap(IntPtr resources, int identifier);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate IntPtr LoadImage(IntPtr resources, int identifier, int type, int width, int height, int flags);
    [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Ansi)]
    private delegate int CreateKey(IntPtr parent, string path, int reserved, IntPtr keyClass, int options,
        int access, IntPtr security, out IntPtr key, IntPtr disposition);
    [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Ansi)]
    private delegate int QueryValue(IntPtr key, string name, IntPtr reserved,
        out int type, out int value, ref int size);
    [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Ansi)]
    private delegate int SetValue(IntPtr key, string name, int reserved, int type, ref int value, int size);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int CloseKey(IntPtr key);

    private static void Require(bool value, string message)
    {
        if (!value) throw new InvalidOperationException(message);
    }

    private static T Function<T>(IntPtr pointer) where T : class
    {
        return (T)(object)Marshal.GetDelegateForFunctionPointer(pointer, typeof(T));
    }

    private static IntPtr CallTarget(IntPtr library, int site)
    {
        Require(Marshal.ReadByte(library, site) == 0xe8, "No relative call at " + site.ToString("x") + ".");
        return IntPtr.Add(library, site + 5 + Marshal.ReadInt32(library, site + 1));
    }

    private static IntPtr Zeroed(int size)
    {
        IntPtr pointer = Marshal.AllocHGlobal(size);
        Marshal.Copy(new byte[size], 0, pointer, size);
        return pointer;
    }

    private static void WriteText(IntPtr pointer, int offset, string value)
    {
        byte[] data = Encoding.Default.GetBytes(value + "\0");
        Marshal.Copy(data, 0, IntPtr.Add(pointer, offset), data.Length);
    }

    private static void VerifyBitmap(IntPtr handle, string png)
    {
        Require(handle != IntPtr.Zero, "No bitmap for " + png);
        try
        {
            using (var native = Image.FromHbitmap(handle))
            using (var expected = new Bitmap(png))
            {
                Require(native.Size == expected.Size, "Bitmap dimensions changed.");
                for (int y = 0; y < native.Height; y++)
                    for (int x = 0; x < native.Width; x++)
                        if (native.GetPixel(x, y).ToArgb() != expected.GetPixel(x, y).ToArgb())
                            throw new InvalidOperationException("Bitmap pixel differs at " + x + "," + y + " in " + png);
            }
        }
        finally { DeleteObject(handle); }
    }

    private static IntPtr SetImport(IntPtr ui, int rva, IntPtr pointer)
    {
        IntPtr slot = IntPtr.Add(ui, rva);
        var size = new UIntPtr(4);
        int protection, ignored;
        Require(VirtualProtect(slot, size, 4, out protection), "Could not stage the test registry.");
        IntPtr old = Marshal.ReadIntPtr(slot);
        Marshal.WriteIntPtr(slot, pointer);
        Require(VirtualProtect(slot, size, protection, out ignored), "Could not restore import protection.");
        return old;
    }

    private static string SplashFile(string theme, int id, bool startupFixes)
    {
        int source = id;
        if (startupFixes && id == 110) source = 112;
        if (startupFixes && id == 113) source = 115;
        return Path.Combine(theme, "splash-" + source + ".png");
    }

    private static void VerifyArt(IntPtr ui, IntPtr resources, string review, bool startupFixes)
    {
        const int cachedTheme = 0x11ea24;
        int next = 0, writes = 0;
        var registry = new IntPtr(0x123456);
        CreateKey open = delegate(IntPtr parent, string path, int reserved, IntPtr keyClass,
            int options, int access, IntPtr security, out IntPtr key, IntPtr disposition) {
            key = registry;
            return path == @"Software\MisakaChey\MISAKA Scan" && access == 3 ? 0 : 5;
        };
        QueryValue query = delegate(IntPtr key, string name, IntPtr reserved, out int type, out int value, ref int size) {
            type = 4;
            value = next;
            return key == registry && name == "NextFlower" && size == 4 ? 0 : 2;
        };
        SetValue set = delegate(IntPtr key, string name, int reserved, int type, ref int value, int size) {
            if (key != registry || name != "NextFlower" || type != 4 || size != 4) return 5;
            next = value;
            writes++;
            return 0;
        };
        CloseKey close = delegate(IntPtr key) { return 0; };
        int[] slots = { 0xbf020, 0xbf004, 0xbf024, 0xbf000 };
        Delegate[] stubs = { open, query, set, close };
        var previous = new IntPtr[slots.Length];
        var splash = Function<LoadBitmap>(CallTarget(ui, 0x12a8));
        var about = Function<LoadBitmap>(CallTarget(ui, 0x1630));
        var header = Function<LoadImage>(CallTarget(ui, 0x16fd1));
        for (int i = 0; i < slots.Length; i++)
            previous[i] = SetImport(ui, slots[i], Marshal.GetFunctionPointerForDelegate(stubs[i]));
        try
        {
            // The production mutex and bitmap APIs run normally. Only the
            // new preference value is simulated inside this test process.
            for (int launch = 0; launch <= Flowers.Length; launch++)
            {
                Marshal.WriteInt32(ui, cachedTheme, 0);
                int theme = launch % Flowers.Length;
                string path = Path.Combine(review, Flowers[theme]);
                VerifyBitmap(splash(resources, 113), SplashFile(path, 113, startupFixes));
                VerifyBitmap(header(resources, 100, 0, 0, 0, 0x1000), Path.Combine(path, "header.png"));
                VerifyBitmap(about(resources, 110), SplashFile(path, 110, startupFixes));
                if (launch == 0)
                    foreach (int id in new[] { 111, 112, 114, 115 })
                        VerifyBitmap(splash(resources, id), SplashFile(path, id, startupFixes));
                Require(writes == launch + 1 && next == (theme + 1) % Flowers.Length,
                    "The sequence did not advance exactly once per launch.");
            }
            Marshal.WriteInt32(ui, cachedTheme, 0);
            next = 42;
            VerifyBitmap(splash(resources, 115), Path.Combine(review, Flowers[0], "splash-115.png"));
            Require(next == 1, "Unrecognized preference did not reset the sequence.");
        }
        finally
        {
            for (int i = 0; i < slots.Length; i++) SetImport(ui, slots[i], previous[i]);
            GC.KeepAlive(stubs);
        }
        Console.WriteLine("All 11 paired art choices, wraparound and once-per-launch persistence passed."
            + (startupFixes ? " All six splash variants include the correct Digital ICE badge." : ""));
    }

    private sealed class SplashMessageWindow : NativeWindow
    {
        internal const int FinishMessage = 0x8001;
        private readonly IntPtr splash;

        internal SplashMessageWindow(IntPtr splash)
        {
            this.splash = splash;
            CreateHandle(new CreateParams { Parent = new IntPtr(-3) }); // Message-only HWND.
            Marshal.WriteIntPtr(splash, 0x0c, Handle);
        }

        protected override void WndProc(ref Message message)
        {
            if (message.Msg == FinishMessage) Marshal.WriteInt32(splash, 0x20, 1);
            base.WndProc(ref message);
        }
    }

    private static void VerifyStartupWait(IntPtr ui, bool startupFixes)
    {
        var wait = Function<WaitForSplash>(CallTarget(ui, 0x89083));
        IntPtr splash = Zeroed(0x30);
        var clock = new Stopwatch();
        try
        {
            Marshal.WriteInt32(splash, 0x1c, 1);
            double cpu;
            using (var process = Process.GetCurrentProcess())
            {
                TimeSpan before = process.TotalProcessorTime;
                clock.Start();
                Marshal.WriteInt32(splash, 0x24, unchecked((int)GetTickCount()));
                wait(splash);
                clock.Stop();
                cpu = (process.TotalProcessorTime - before).TotalMilliseconds;
            }
            Console.WriteLine("Startup wait: {0} ms wall, {1:F0} ms CPU.", clock.ElapsedMilliseconds, cpu);
            int expected = startupFixes ? 450 : 2000;
            Require(clock.ElapsedMilliseconds >= expected - 30 && clock.ElapsedMilliseconds <= expected + 350,
                "Unexpected startup dwell.");
            if (!startupFixes) return;
            Require(cpu < 150, "The startup loop busy-polls its idle message queue.");

            var window = new SplashMessageWindow(splash);
            try
            {
                IntPtr handle = window.Handle;
                using (var signal = new System.Threading.Timer(
                    _ => PostMessageW(handle, SplashMessageWindow.FinishMessage, IntPtr.Zero, IntPtr.Zero),
                    null, 50, Timeout.Infinite))
                {
                    clock.Restart();
                    Marshal.WriteInt32(splash, 0x24, unchecked((int)GetTickCount()));
                    wait(splash);
                    clock.Stop();
                }
                Require(Marshal.ReadInt32(splash, 0x20) == 1 && clock.ElapsedMilliseconds < 400,
                    "The startup wait did not dispatch the close message promptly.");
                Require(Marshal.ReadIntPtr(splash, 0x0c) == IntPtr.Zero, "The splash handle was not closed.");
                Console.WriteLine("Startup wait handled a queued window message in {0} ms.",
                    clock.ElapsedMilliseconds);
            }
            finally { if (window.Handle != IntPtr.Zero) window.DestroyHandle(); }
        }
        finally { Marshal.FreeHGlobal(splash); }
    }

    private static void VerifyFormats(IntPtr ui, string application)
    {
        const int formatGlobal = 0x11c074, pathModule = 0x11c080, resourceState = 0x11c07c;
        var count = Function<FormatOperation>(IntPtr.Add(ui, 0x2d8f0));
        var load = Function<FormatOperation>(IntPtr.Add(ui, 0x2e5a0));
        var populate = Function<FormatOperation>(IntPtr.Add(ui, 0x30aa0));
        IntPtr owner = Zeroed(0x1000), metadata = Zeroed(Encoders.Length * FormatStride);
        IntPtr resources = Zeroed(24), dialog = Zeroed(0x600);
        IntPtr oldFormat = Marshal.ReadIntPtr(ui, formatGlobal), oldPath = Marshal.ReadIntPtr(ui, pathModule);
        IntPtr oldResource = Marshal.ReadIntPtr(ui, resourceState);
        var loaded = new List<IntPtr>();
        try
        {
            Marshal.WriteIntPtr(ui, pathModule, ui);
            Marshal.WriteIntPtr(ui, resourceState, resources);
            Marshal.WriteIntPtr(ui, formatGlobal, owner);
            WriteText(owner, 0x758, Path.Combine(application, "FFmt"));
            int slots = count(owner);
            Require(slots == Encoders.Length, "The loader must allocate exactly five slots.");
            Marshal.WriteIntPtr(owner, 0x10, metadata);
            Marshal.WriteInt32(owner, 0x18, slots);
            int initialized = load(owner);
            Require(initialized == 1 && count(owner) == Encoders.Length,
                "Native encoder initialization failed with " + initialized + " / " + count(owner) + ".");
            for (int i = 0; i < Encoders.Length; i++)
            {
                IntPtr row = IntPtr.Add(metadata, i * FormatStride);
                IntPtr module = Marshal.ReadIntPtr(row, 0x644);
                if (module != IntPtr.Zero) loaded.Add(module);
                string file = Path.GetFileName(Marshal.PtrToStringAnsi(row));
                string label = Marshal.PtrToStringAnsi(IntPtr.Add(row, 0x144));
                Require(String.Equals(Encoders[i], file, StringComparison.OrdinalIgnoreCase) && label == Labels[i],
                        "Unexpected native encoder " + file + " / " + label);
            }

            using (var window = new Form())
            {
                IntPtr combo = CreateWindowExA(0, "COMBOBOX", "", 0x40000003,
                    0, 0, 240, 150, window.Handle, new IntPtr(0x454), IntPtr.Zero, IntPtr.Zero);
                Require(combo != IntPtr.Zero, "Could not create File Save Settings combo.");
                Marshal.WriteIntPtr(dialog, 0x0c, window.Handle);
                WriteText(dialog, 0x430, "epmtf.dll");
                WriteText(dialog, 0x32c, "tif");
                Require(populate(dialog) == 1, "Could not populate the native save format dropdown.");
                Require(SendMessageA(combo, ComboCount, IntPtr.Zero, null).ToInt32() == Labels.Length,
                    "Extra file types are visible.");
                for (int i = 0; i < Labels.Length; i++)
                {
                    var item = new StringBuilder(128);
                    SendMessageA(combo, ComboText, new IntPtr(i), item);
                    Require(item.ToString() == Labels[i], "Unexpected at dropdown row " + i);
                }
                Require(SendMessageA(combo, ComboSelection, IntPtr.Zero, null).ToInt32() == 0,
                    "Retired format did not fall back to TIFF.");
                WriteText(dialog, 0x430, "Epjpg.dll");
                WriteText(dialog, 0x32c, "jpg");
                Require(populate(dialog) == 1 &&
                        SendMessageA(combo, ComboSelection, IntPtr.Zero, null).ToInt32() == 3,
                        "The existing JPEG choice was not kept.");
            }
            Console.WriteLine("Native format initialization, five dropdown rows and persisted selection passed.");
        }
        finally
        {
            foreach (var module in loaded) FreeLibrary(module);
            Marshal.WriteIntPtr(ui, resourceState, oldResource);
            Marshal.WriteIntPtr(ui, pathModule, oldPath);
            Marshal.WriteIntPtr(ui, formatGlobal, oldFormat);
            foreach (var pointer in new[] { owner, metadata, resources, dialog }) Marshal.FreeHGlobal(pointer);
        }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        bool startupFixes = args.Length == 3 && args[2] == "--startup-fixes";
        Require((args.Length == 2 || startupFixes) && IntPtr.Size == 4,
            "Pass a staged es00eb directory and the approved review directory.");
        string application = Path.GetFullPath(args[0]);
        const uint NativeSearch = 0x100 | 0x800; // DLL directory and System32.
        SetErrorMode(1); // Report load failures in the test console.
        IntPtr ui = IntPtr.Zero, art = IntPtr.Zero;
        try
        {
            ui = LoadLibraryExW(Path.Combine(application, "Esui.dll"), IntPtr.Zero, NativeSearch);
            if (ui == IntPtr.Zero)
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Native load of Esui.dll failed.");
            art = LoadLibraryExW(Path.Combine(application, "EsciRes.dll"), IntPtr.Zero, NativeSearch);
            if (art == IntPtr.Zero)
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Native load of EsciRes.dll failed.");
            Console.WriteLine("Windows loaded Esui.dll and EsciRes.dll as native x86 modules.");
            VerifyStartupWait(ui, startupFixes);
            VerifyArt(ui, art, Path.GetFullPath(args[1]), startupFixes);
            VerifyFormats(ui, application);
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error.ToString());
            return 1;
        }
        finally
        {
            if (art != IntPtr.Zero) FreeLibrary(art);
            if (ui != IntPtr.Zero) FreeLibrary(ui);
        }
    }
}
