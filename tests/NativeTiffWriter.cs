using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;

// Opens the original TIFF engine inside a project test process. No scanner is required.
internal static class NativeTiffWriter
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr LoadLibraryExW(string path, IntPtr reserved, uint flags);
    [DllImport("kernel32.dll")]
    private static extern bool FreeLibrary(IntPtr module);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr VirtualAlloc(IntPtr address, UIntPtr size, uint allocation, uint protection);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool VirtualProtect(IntPtr address, UIntPtr size, uint protection, out uint previous);
    [DllImport("kernel32.dll")]
    private static extern bool VirtualFree(IntPtr address, UIntPtr size, uint freeType);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")]
    private static extern bool FlushInstructionCache(IntPtr process, IntPtr address, UIntPtr size);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate IntPtr Open([MarshalAs(UnmanagedType.LPStr)] string path,
        [MarshalAs(UnmanagedType.LPStr)] string mode);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int SetField(IntPtr file, int tag, IntPtr arguments);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int WriteRow(IntPtr file, byte[] data, int row, int plane);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void Close(IntPtr file);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int SelectCompression(IntPtr state, int requested);

    private const int DispatchRva = 0x6b27;
    private const int SuccessRva = 0x6bc7;
    private const int FailureRva = 0x6c16;
    private const int DispatchLength = 96;

    private static T Procedure<T>(IntPtr module, int rva) where T : class
    {
        return (T)(object)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(module, rva), typeof(T));
    }

    private static void Set(SetField setField, IntPtr file, int tag, byte[] payload)
    {
        var args = Marshal.AllocHGlobal(payload.Length);
        try
        {
            Marshal.Copy(payload, 0, args, payload.Length);
            if (setField(file, tag, args) != 1)
                throw new InvalidOperationException("Could not set TIFF tag " + tag.ToString(CultureInfo.InvariantCulture));
        }
        finally { Marshal.FreeHGlobal(args); }
    }

    private static void WriteSample(IntPtr module, SelectCompression select, string path,
        int requested, int channels, int bits, string byteOrder)
    {
        const int width = 512, height = 512;
        var open = Procedure<Open>(module, 0x19b30);
        var set = Procedure<SetField>(module, 0x81d0);
        var write = Procedure<WriteRow>(module, 0x1a3b0);
        var close = Procedure<Close>(module, 0x7040);
        if (File.Exists(path)) throw new IOException("Test output already exists.");
        IntPtr file = open(path, "w" + byteOrder);
        if (file == IntPtr.Zero) throw new IOException("Native TIFFOpen failed.");
        try
        {
            Set(set, file, 256, BitConverter.GetBytes(width));
            Set(set, file, 257, BitConverter.GetBytes(height));
            Set(set, file, 277, BitConverter.GetBytes(channels));
            Set(set, file, 258, BitConverter.GetBytes(bits));
            Set(set, file, 284, BitConverter.GetBytes(1));
            Set(set, file, 262, BitConverter.GetBytes(channels == 3 ? 2 : 1));
            Set(set, file, 278, BitConverter.GetBytes(16));
            Set(set, file, 282, BitConverter.GetBytes(300.0));
            Set(set, file, 283, BitConverter.GetBytes(300.0));
            Set(set, file, 296, BitConverter.GetBytes(2));
            var state = new byte[0x388];
            Array.Copy(BitConverter.GetBytes(file.ToInt32()), 0, state, 0x384, 4);
            IntPtr data = Marshal.AllocHGlobal(state.Length);
            var timer = Stopwatch.StartNew();
            try
            {
                Marshal.Copy(state, 0, data, state.Length);
                int compression = select(data, requested);
                if (compression != (requested == 5 || requested == 32773 ? requested : 1))
                    throw new InvalidOperationException("The native compression branch returned " + compression);
                var row = new byte[width * channels * bits / 8];
                for (int y = 0; y < height; y++)
                {
                    for (int x = 0; x < width; x++)
                    {
                        for (int c = 0; c < channels; c++)
                        {
                            int index = (x * channels + c) * bits / 8;
                            int value = (x / 8 * 23 + y / 16 * 13 + c * 641) * 31;
                            row[index] = (byte)value;
                            if (bits == 16) row[index + 1] = (byte)(value >> 8);
                        }
                    }
                    if (write(file, row, y, 0) != 1)
                        throw new IOException("Native TIFFWriteScanline failed.");
                }
            }
            finally { Marshal.FreeHGlobal(data); }
            Console.WriteLine("{0},{1},{2},{3},{4}", requested, channels, bits, byteOrder,
                timer.Elapsed.TotalMilliseconds.ToString("F2", CultureInfo.InvariantCulture));
        }
        finally { close(file); }
    }

    private static IntPtr MakeReplay(IntPtr module)
    {
        var size = new UIntPtr(512u);
        IntPtr address = VirtualAlloc(IntPtr.Zero, size, 0x3000, 4);
        if (address == IntPtr.Zero) throw new InvalidOperationException("Replay allocation failed.");
        try
        {
            byte[] prefix = { 0x56, 0x57, 0x8b, 0x74, 0x24, 0x0c, 0x8b, 0x7c, 0x24, 0x10 };
            byte[] body = new byte[DispatchLength];
            Marshal.Copy(IntPtr.Add(module, DispatchRva), body, 0, body.Length);
            int cursor = 18;
            if (body[0] != 0x81 || body[cursor] != 0x57)
                throw new InvalidOperationException("Unexpected dispatch body.");
            for (; cursor < body.Length;)
            {
                byte opcode = body[cursor];
                if (opcode == 0xe8 || opcode == 0xe9 || opcode == 0x0f && body[cursor + 1] == 0x84)
                {
                    int start = cursor + (opcode == 0x0f ? 2 : 1);
                    int originalTarget = DispatchRva + start + 4 + BitConverter.ToInt32(body, start);
                    int target;
                    if (originalTarget == SuccessRva) target = address.ToInt32() + 384;
                    else if (originalTarget == FailureRva) target = address.ToInt32() + 400;
                    else if (originalTarget == 0x81d0) target = module.ToInt32() + originalTarget;
                    else throw new InvalidOperationException("Unexpected dispatch branch target.");
                    int next = address.ToInt32() + prefix.Length + start + 4;
                    Array.Copy(BitConverter.GetBytes(unchecked(target - next)), 0, body, start, 4);
                    cursor = start + 4;
                }
                else if (opcode == 0xcc) break;
                else if (opcode == 0x57 || opcode == 0x50) cursor++;
                else if (opcode == 0x8b || opcode == 0x85) cursor += 2;
                else if (opcode == 0x68) cursor += 5;
                else if (opcode == 0xff) cursor += 6;
                else if (opcode == 0x83) cursor += 3;
                else throw new InvalidOperationException("Unexpected replay instruction.");
            }
            Marshal.Copy(prefix, 0, address, prefix.Length);
            Marshal.Copy(body, 0, IntPtr.Add(address, prefix.Length), body.Length);
            byte[] success = { 0x8b, 0xc7, 0x5f, 0x5e, 0xc3 };
            byte[] failure = { 0x33, 0xc0, 0x5f, 0x5e, 0xc3 };
            Marshal.Copy(success, 0, IntPtr.Add(address, 384), success.Length);
            Marshal.Copy(failure, 0, IntPtr.Add(address, 400), failure.Length);
            uint previous;
            if (!VirtualProtect(address, size, 0x20, out previous) ||
                !FlushInstructionCache(GetCurrentProcess(), address, size))
                throw new InvalidOperationException("Could not enable the replay page.");
            return address;
        }
        catch { VirtualFree(address, UIntPtr.Zero, 0x8000); throw; }
    }

    private static int Main(string[] args)
    {
        if (IntPtr.Size != 4 || args.Length != 2) throw new ArgumentException("Use x86 and give the plugin and output paths.");
        string plugin = Path.GetFullPath(args[0]);
        string output = Path.GetFullPath(args[1]);
        IntPtr module = LoadLibraryExW(plugin, IntPtr.Zero, 0x100 | 0x800);
        if (module == IntPtr.Zero)
            throw new InvalidOperationException("Could not load the project TIFF plugin: " + Marshal.GetLastWin32Error());
        IntPtr replay = IntPtr.Zero;
        try
        {
            replay = MakeReplay(module);
            var select = Procedure<SelectCompression>(replay, 0);
            foreach (int compression in new[] { 1, 5, 7, 32773 })
                foreach (int channels in new[] { 1, 3 })
                    foreach (int bits in new[] { 8, 16 })
                        foreach (string order in new[] { "l", "b" })
                            WriteSample(module, select, Path.Combine(output, String.Format(
                                "{0}-{1}-{2}-{3}.tif", compression, channels, bits, order)),
                                compression, channels, bits, order);
            return 0;
        }
        finally
        {
            if (replay != IntPtr.Zero) VirtualFree(replay, UIntPtr.Zero, 0x8000);
            FreeLibrary(module);
        }
    }
}
