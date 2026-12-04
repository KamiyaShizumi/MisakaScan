using System;
using System.IO;
using System.Runtime.InteropServices;

// Replays the packed Esui row-to-paint adapters with deterministic Win32 test callbacks.
internal static class NativeProgressivePreview
{
    private const int RowCall = 0x59f3f, RowCopy = 0x520d0, Dialog = 0x5c2c0, Config = 0x1c100, Wrapper = 0x1000;
    [DllImport("kernel32.dll")] private static extern IntPtr VirtualAlloc(IntPtr start, UIntPtr size, uint type, uint protect);
    [DllImport("kernel32.dll")] private static extern bool VirtualFree(IntPtr start, UIntPtr size, uint type);
    [DllImport("kernel32.dll")] private static extern bool VirtualProtect(IntPtr start, UIntPtr size, uint protect, out uint old);
    [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] private static extern bool FlushInstructionCache(IntPtr process, IntPtr start, UIntPtr size);
    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate byte Rows(IntPtr preview, IntPtr bytes, IntPtr band);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Paint(IntPtr window, int message, int wparam, IntPtr drawItem);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Function0();
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Function1(int first);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Function2(int first, int second);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Function3(int first, int second, int third);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Function4(int first, int second, int third, int fourth);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Launch(int parent, int operation, IntPtr executable, IntPtr arguments, int folder, int show);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Stretch(int hdc, int x, int y, int w, int h, int sx, int sy, int sw, int sh,
        IntPtr pixels, IntPtr bitmap, int usage, int rop);

    private static void Require(bool pass, string error)
    {
        if (!pass) throw new InvalidOperationException(error);
    }

    private static void Copy(IntPtr image, int offset, byte[] bytes)
    {
        Marshal.Copy(bytes, 0, IntPtr.Add(image, offset), bytes.Length);
    }

    private static int Target(byte[] dll, int offset, byte opcode)
    {
        Require(dll[offset] == opcode, "Unexpected packed Esui hook.");
        return offset + 5 + BitConverter.ToInt32(dll, offset + 1);
    }

    private static int Main(string[] args)
    {
        Require(IntPtr.Size == 4 && (args.Length == 1 || args.Length == 2 && args[1] == "--scan-tools"),
            "Run the x86 replay with the packed Esui.dll.");
        bool scanTools = args.Length == 2;
        byte[] dll = File.ReadAllBytes(args[0]);
        int row = Target(dll, RowCall, 0xe8), paint = Target(dll, Dialog, 0xe9);
        int pe = BitConverter.ToInt32(dll, 60);
        int text = pe + 24 + BitConverter.ToUInt16(dll, pe + 20);
        int end = BitConverter.ToInt32(dll, text + 8) + 0x1000;
        Require(0xbe8ed < row && row < paint && paint < end && end < 0xbf000, "Bad hook range.");
        UIntPtr length = new UIntPtr(0xc0000u);
        IntPtr image = VirtualAlloc(IntPtr.Zero, length, 0x3000, 4);
        Require(image != IntPtr.Zero, "Executable replay allocation failed.");
        var item = Marshal.AllocHGlobal(48);
        var preview = Marshal.AllocHGlobal(0x300);
        var dib = Marshal.AllocHGlobal(64);
        var band = Marshal.AllocHGlobal(32);
        var pixels = Marshal.AllocHGlobal(16);
        try
        {
            Marshal.Copy(dll, row, IntPtr.Add(image, row), end - row);
            Marshal.Copy(dll, RowCopy, IntPtr.Add(image, RowCopy), 0xc1);
            Marshal.Copy(dll, Dialog, IntPtr.Add(image, Dialog), 5);
            // The fallback reaches the original entry after replaying its three overwritten instructions.
            Copy(image, Dialog + 5, new byte[] {0x5e,0x5b,0x83,0xc4,0x30,0xb8,0x34,0x12,0,0,0xc2,0x10,0});
            if (scanTools)
            {
                int config = Target(dll, Config, 0xe9);
                Require(paint < config && config < end, "Bad configuration hook range.");
                Marshal.Copy(dll, Config, IntPtr.Add(image, Config), 7);
                Copy(image, Config + 7, new byte[] {0x83,0xc4,0x10,0xb8,0x34,0x12,0,0,0xc2,0x10,0});
            }
            var wrapper = new byte[] {0xe9,0,0,0,0};
            Array.Copy(BitConverter.GetBytes(row - Wrapper - 5), 0, wrapper, 1, 4);
            Copy(image, Wrapper, wrapper);
            int invalidations = 0, paints = 0, synchronousUpdates = 0, currentThread = 42;
            bool enabled = false, childExists = true;
            Function2 getChild = (w, id) => w == 8 && id == 0x401 && childExists ? 12 : w == 30 && id == 0x401 ? 31 : 0;
            Function3 invalidate = (w, rect, erase) => {
                Require(w == 12 && rect == 0 && erase == 0, "Queued invalidation parameters differ.");
                invalidations++;
                return 1;
            };
            Function1 windowEnabled = w => enabled ? 1 : 0;
            Function2 getState = (w, index) => w == 8 && index == 8 ? preview.ToInt32() : 0;
            Function1 brush = id => id == 3 ? 60 : 0;
            Function3 fill = (dc, rect, fillBrush) => dc == 44 && fillBrush == 60 ? 1 : 0;
            Function2 stretchMode = (dc, mode) => dc == 44 && mode == 3 ? 1 : 0;
            Stretch stretch = (dc, x, y, w, h, sx, sy, sw, sh, p, bitmap, usage, rop) => {
                Require(dc == 44 && x == 2 && y == 3 && w == 12 && h == 8 &&
                    sx == 0 && sy == 0 && sw == 2 && sh == 2 && usage == 0 && rop == 0xcc0020 &&
                    bitmap == dib && p == IntPtr.Add(dib, 40), "Live DIB call parameters differ.");
                Require(Marshal.ReadByte(p, 8) == 19 && Marshal.ReadByte(p, 10) == 231 &&
                    Marshal.ReadByte(p, 0) == 0, "Only captured rows should be painted.");
                paints++;
                return 2;
            };
            Function2 windowThread = (w, pid) => w == 12 && pid == 0 ? 42 : 0;
            Function1 user32Module = name => Marshal.PtrToStringAnsi(new IntPtr(name)) == "USER32.dll" ? 20 : 0;
            Function2 findProc = (handle, name) => handle == 20 && Marshal.PtrToStringAnsi(new IntPtr(name)) == "GetWindowThreadProcessId"
                ? Marshal.GetFunctionPointerForDelegate(windowThread).ToInt32() : 0;
            Function0 thread = () => currentThread;
            Function1 update = w => { Require(w == 12, "Synchronous redraw used the wrong window."); synchronousUpdates++; return 1; };
            var callbacks = new Delegate[] {getChild, invalidate, windowEnabled, getState, brush, fill, stretchMode, stretch,
                user32Module, findProc, thread, update, windowThread};
            int[] slots = {0xbf470,0xbf46c,0xbf420,0xbf45c,0xbf050,0xbf398,0xbf060,0xbf108,
                0xbf214,0xbf28c,0xbf1b4,0xbf44c};
            for (int i = 0; i < slots.Length; i++)
                Marshal.WriteIntPtr(image, slots[i], Marshal.GetFunctionPointerForDelegate(callbacks[i]));
            int launches = 0, cancellations = 0, nativePreviews = 0;
            Function1 getParent = w => w == 8 ? 20 : w == 20 ? 30 : 0;
            Function4 post = (w, message, command, child) => {
                if (w == 20 && message == 0x471 && command == 5 && child == 0) cancellations++;
                else if (w == 30 && message == 0x111 && command == 0x401 && child == 31 && cancellations == 1) nativePreviews++;
                else throw new InvalidOperationException("Unexpected window message or order.");
                return 1;
            };
            Function3 moduleFile = (module, buffer, capacity) => {
                byte[] path = System.Text.Encoding.ASCII.GetBytes("C:\\test folder\\escndv.exe\0");
                Require(module == 0 && path.Length < capacity, "Unexpected module path request.");
                Marshal.Copy(path, 0, new IntPtr(buffer), path.Length);
                return path.Length - 1;
            };
            Function2 copyPath = (dest, source) => {
                byte[] path = System.Text.Encoding.ASCII.GetBytes(Marshal.PtrToStringAnsi(new IntPtr(source)) + "\0");
                Marshal.Copy(path, 0, new IntPtr(dest), path.Length);
                return dest;
            };
            Launch launch = (window, verb, path, argsText, folder, show) => {
                string[] modes = {"extra", "single"};
                Require(window == 8 && verb == 0 && folder == 0 && show == 1 &&
                    Marshal.PtrToStringAnsi(path) == @"C:\test folder\MisakaScanTools\MisakaScanLauncher.exe" &&
                    Marshal.PtrToStringAnsi(argsText) == modes[launches], "Incorrect launcher target.");
                launches++;
                return 42;
            };
            var scanCallbacks = new Delegate[] {moduleFile, copyPath, launch, getParent, post};
            var scanSlots = new[] {0xbf2b0, 0xbf2b4, 0xbf2d0, 0xbf344, 0xbf3b8};
            if (scanTools)
                for (int i = 0; i < scanSlots.Length; i++)
                    Marshal.WriteIntPtr(image, scanSlots[i], Marshal.GetFunctionPointerForDelegate(scanCallbacks[i]));
            uint old;
            Require(VirtualProtect(image, length, 0x20, out old) &&
                FlushInstructionCache(GetCurrentProcess(), image, length), "Could not run the progressive replay.");
            Rows rows = (Rows)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(image, Wrapper), typeof(Rows));
            Paint draw = (Paint)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(image, Dialog), typeof(Paint));
            Marshal.Copy(new byte[0x300], 0, preview, 0x300);
            Marshal.Copy(new byte[64], 0, dib, 64);
            Marshal.Copy(new byte[32], 0, band, 32);
            Marshal.Copy(new byte[48], 0, item, 48);
            Marshal.WriteInt32(preview, 0xc, 8);
            Marshal.WriteIntPtr(preview, 0x2ae, dib);
            Marshal.WriteIntPtr(preview, 0x2b2, IntPtr.Add(dib, 40));
            Marshal.WriteInt32(preview, 0x2b6, 2);
            Marshal.WriteInt32(preview, 0x2ba, 2);
            Marshal.WriteInt32(preview, 0x2be, 8);
            Marshal.WriteInt32(preview, 0x2c2, 24);
            Marshal.WriteInt32(dib, 0, 40);
            Marshal.WriteInt32(dib, 4, 2);
            Marshal.WriteInt32(dib, 8, 2);
            Marshal.WriteInt16(dib, 12, 1);
            Marshal.WriteInt16(dib, 14, 24);
            Marshal.WriteInt32(item, 4, 0x401);
            Marshal.WriteInt32(item, 24, 44);
            Marshal.Copy(new[] {2, 3, 14, 11}, 0, IntPtr.Add(item, 28), 4);
            Marshal.WriteInt32(band, 4, 8);
            Marshal.WriteInt32(band, 12, 1);
            Marshal.Copy(new byte[] {231, 42, 19, 126, 65, 98, 0, 0}, 0, pixels, 8);
            Require(rows(preview, pixels, band) == 1 && invalidations == 1 && synchronousUpdates == 1,
                "The first band did not request an immediate paint on the UI thread.");
            Require(draw(new IntPtr(8), 0x2b, 0x401, item) == 1 && paints == 1, "First band was not painted.");
            currentThread = 43;
            Require(rows(preview, pixels, band) == 1 && invalidations == 2 && synchronousUpdates == 1,
                "The acquisition worker should invalidate without blocking on the UI thread.");
            enabled = true;
            Require(draw(new IntPtr(8), 0x2b, 0x401, item) == 0x1234 && paints == 1, "Normal completed draw should fall through.");
            enabled = false;
            Marshal.WriteInt32(preview, 0x46, 1);
            Require(rows(preview, pixels, band) == 1 && invalidations == 2, "Thumbnail should preserve original row callback.");
            Require(draw(new IntPtr(8), 0x2b, 0x401, item) == 0x1234, "Thumbnail should use original paint.");
            Marshal.WriteInt32(preview, 0x46, 0);
            Marshal.WriteIntPtr(preview, 0x2ae, IntPtr.Zero);
            Require(draw(new IntPtr(8), 0x2b, 0x401, item) == 0x1234, "Canceled preview should use original paint.");
            Require(draw(new IntPtr(8), 5, 0, IntPtr.Zero) == 0x1234, "Non-draw message should be forwarded.");
            childExists = false;
            Require(rows(preview, pixels, band) == 1 && invalidations == 2, "Absent child should skip paint.");
            if (scanTools)
            {
                Paint settings = (Paint)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(image, Config), typeof(Paint));
                IntPtr button = new IntPtr(12);
                Require(settings(new IntPtr(8), 0x110, 0, button) == 0x1234, "Property page initialization should be forwarded.");
                Require(settings(new IntPtr(8), 0x111, 0x1c20, button) == 1 && launches == 0 && nativePreviews == 1, "Preview did not use the native command.");
                Require(settings(new IntPtr(8), 0x111, 0x1c00, button) == 1 && launches == 1 && cancellations == 2, "Extra-Exposure button failed.");
                Require(settings(new IntPtr(8), 0x111, 0x1c10, button) == 1 && launches == 2 && cancellations == 3, "Single scan button failed.");
                Require(settings(new IntPtr(8), 0x111, 0x58b, button) == 0x1234, "Original quality control should be forwarded.");
                Require(settings(new IntPtr(8), 0x111, 0x1c00, IntPtr.Zero) == 0x1234 && launches == 2, "Non-button command should be forwarded.");
                Require(draw(new IntPtr(8), 0x112, 0x1c00, IntPtr.Zero) == 0x1234 && launches == 2, "Old system menu path should be inactive.");
            }
            GC.KeepAlive(callbacks);
            GC.KeepAlive(scanCallbacks);
            Console.WriteLine(scanTools ? "Packaged Esui passed configuration buttons, row paint and fallback checks." :
                "Packaged Esui passed progressive RGB row paint and five fallback checks.");
            return 0;
        }
        finally
        {
            Marshal.FreeHGlobal(item);
            Marshal.FreeHGlobal(preview);
            Marshal.FreeHGlobal(dib);
            Marshal.FreeHGlobal(band);
            Marshal.FreeHGlobal(pixels);
            VirtualFree(image, UIntPtr.Zero, 0x8000);
        }
    }
}
