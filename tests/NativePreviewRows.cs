using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

// Runs only the Esui image-copy routine in an x86 test process using synthetic memory.
internal static class NativePreviewRows
{
    private const int CopyOffset = 0x520d0;
    private const int CopySize = 0xc1;
    private const int MemcpyCall = 0x4f;
    private const int ShimOffset = 0xd0;
    private const string SourceHash = "d7d00b184a2ad895278a8a57b4c21a2d01296a1a9e3d35155197a7635b7cecfa";

    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate byte ReceiveRows(IntPtr preview, IntPtr pixels, IntPtr band);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr VirtualAlloc(IntPtr address, UIntPtr size, uint allocation, uint protection);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool VirtualProtect(IntPtr address, UIntPtr size, uint protection, out uint previous);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool VirtualFree(IntPtr address, UIntPtr size, uint freeType);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool FlushInstructionCache(IntPtr process, IntPtr address, UIntPtr size);

    private static int Main(string[] args)
    {
        if (IntPtr.Size != 4 || args.Length != 1)
            throw new ArgumentException("Run the x86 replay with the project copy of Esui.dll.");
        var source = File.ReadAllBytes(args[0]);
        using (var sha = SHA256.Create())
        {
            string hash = BitConverter.ToString(sha.ComputeHash(source)).Replace("-", "").ToLowerInvariant();
            Require(hash == SourceHash, "Unexpected Esui.dll version.");
        }

        var code = new byte[256];
        Array.Copy(source, CopyOffset, code, 0, CopySize);
        Require(code[MemcpyCall] == 0xe8 && BitConverter.ToInt32(code, MemcpyCall + 1) == 0x5721c,
            "Unexpected original memcpy instruction.");
        // Replace the external call with a local cdecl test shim. The fixture buffers never overlap.
        Array.Copy(BitConverter.GetBytes(ShimOffset - (MemcpyCall + 5)), 0, code, MemcpyCall + 1, 4);
        byte[] shim = {
            0x56, 0x57,                   // push esi, edi
            0x8b, 0x7c, 0x24, 0x0c,       // mov edi, [esp+12] (destination)
            0x8b, 0x74, 0x24, 0x10,       // mov esi, [esp+16] (source)
            0x8b, 0x4c, 0x24, 0x14,       // mov ecx, [esp+20] (byte count)
            0x8b, 0xc7,                   // mov eax, edi
            0xfc, 0xf3, 0xa4,             // cld; rep movsb
            0x5f, 0x5e, 0xc3,             // pop edi, esi; ret
        };
        Array.Copy(shim, 0, code, ShimOffset, shim.Length);

        var size = new UIntPtr((uint)code.Length);
        IntPtr entry = VirtualAlloc(IntPtr.Zero, size, 0x3000, 4);
        Require(entry != IntPtr.Zero, "Could not reserve the replay page.");
        try
        {
            Marshal.Copy(code, 0, entry, code.Length);
            uint previous;
            Require(VirtualProtect(entry, size, 0x20, out previous), "Could not make the replay page executable.");
            Require(FlushInstructionCache(GetCurrentProcess(), entry, size), "Could not flush the replay page.");
            var receive = (ReceiveRows)Marshal.GetDelegateForFunctionPointer(entry, typeof(ReceiveRows));
            VerifyBands(receive, 24, new byte[] { 10, 20, 30, 40, 50, 60 }, new byte[] { 30, 20, 10, 60, 50, 40 });
            VerifyBands(receive, 8, new byte[] { 10, 20 }, new byte[] { 10, 20 });
            Console.WriteLine("Original Esui preview receiver passed x86 24-bit RGB and 8-bit grayscale row replay.");
            return 0;
        }
        finally
        {
            VirtualFree(entry, UIntPtr.Zero, 0x8000);
        }
    }

    private static void VerifyBands(ReceiveRows receive, int depth, byte[] input, byte[] expected)
    {
        const int width = 2, height = 5, guard = 8;
        int stride = (width * depth / 8 + 3) & ~3;
        IntPtr preview = Marshal.AllocHGlobal(0x300);
        IntPtr pixels = Marshal.AllocHGlobal(stride * 2);
        IntPtr bitmap = Marshal.AllocHGlobal(guard * 2 + stride * height);
        IntPtr band = Marshal.AllocHGlobal(0x24);
        try
        {
            Clear(preview, 0x300, 0);
            Clear(band, 0x24, 0);
            Clear(bitmap, guard * 2 + stride * height, 0xce);
            Marshal.WriteIntPtr(preview, 0x2b2, IntPtr.Add(bitmap, guard));
            Marshal.WriteInt32(preview, 0x2b6, width);
            Marshal.WriteInt32(preview, 0x2ba, height);
            Marshal.WriteInt32(preview, 0x2be, stride);
            Marshal.WriteInt32(preview, 0x2c2, depth);
            Marshal.WriteInt32(band, 4, stride);

            WriteBand(receive, preview, pixels, band, stride, input, 0, 2);
            VerifyBitmap(bitmap, guard, stride, height, expected, 2);
            WriteBand(receive, preview, pixels, band, stride, input, 2, 2);
            VerifyBitmap(bitmap, guard, stride, height, expected, 4);
            WriteBand(receive, preview, pixels, band, stride, input, 4, 1);
            VerifyBitmap(bitmap, guard, stride, height, expected, 5);
        }
        finally
        {
            Marshal.FreeHGlobal(band);
            Marshal.FreeHGlobal(bitmap);
            Marshal.FreeHGlobal(pixels);
            Marshal.FreeHGlobal(preview);
        }
    }

    private static void WriteBand(ReceiveRows receive, IntPtr preview, IntPtr pixels, IntPtr band,
        int stride, byte[] input, int y, int rows)
    {
        Clear(pixels, stride * rows, 0x98);
        for (int row = 0; row < rows; row++)
        {
            for (int col = 0; col < input.Length; col++)
                Marshal.WriteByte(pixels, stride * row + col, (byte)(input[col] + y + row));
        }
        Marshal.WriteInt32(band, 0x0c, rows);
        Marshal.WriteInt32(band, 0x14, y);
        Require(receive(preview, pixels, band) == 1, "The native row callback failed.");
    }

    private static void VerifyBitmap(IntPtr bitmap, int guard, int stride, int height, byte[] expected, int received)
    {
        for (int row = 0; row < height; row++)
        {
            for (int col = 0; col < stride; col++)
            {
                byte value = Marshal.ReadByte(bitmap, guard + stride * (height - 1 - row) + col);
                if (row < received && col < expected.Length)
                    Require(value == expected[col] + row, "Native pixel or row order differs from the fixture.");
                else if (row >= received)
                    Require(value == 0xce, "A row that had not arrived was modified.");
            }
        }
        for (int i = 0; i < guard; i++)
        {
            Require(Marshal.ReadByte(bitmap, i) == 0xce, "Unexpected write before the bitmap.");
            Require(Marshal.ReadByte(bitmap, guard + stride * height + i) == 0xce, "Unexpected write after the bitmap.");
        }
    }

    private static void Clear(IntPtr buffer, int length, byte value)
    {
        for (int i = 0; i < length; i++)
            Marshal.WriteByte(buffer, i, value);
    }

    private static void Require(bool condition, string message)
    {
        if (!condition)
            throw new InvalidOperationException(message);
    }
}
