using System;
using System.IO;
using System.Runtime.InteropServices;

// Replay the packaged x86 marquee model without opening the scanner driver.
internal static class NativeMarquees
{
    [DllImport("kernel32.dll")]
    private static extern IntPtr VirtualAlloc(IntPtr address, UIntPtr size, uint type, uint protect);
    [DllImport("kernel32.dll")]
    private static extern bool VirtualFree(IntPtr address, UIntPtr size, uint type);
    [DllImport("kernel32.dll")]
    private static extern bool FlushInstructionCache(IntPtr process, IntPtr address, UIntPtr size);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();

    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate int NativeCall(IntPtr owner);
    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate int NativeArgument(IntPtr owner, int value);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate IntPtr Allocate(int bytes);

    private static void Require(bool value, string error)
    {
        if (!value) throw new InvalidOperationException(error);
    }

    private static void Copy(IntPtr image, byte[] dll, int offset, int length)
    {
        Marshal.Copy(dll, offset, IntPtr.Add(image, offset), length);
    }

    private static T Method<T>(IntPtr image, int offset) where T : class
    {
        return (T)(object)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(image, offset), typeof(T));
    }

    private static int Main(string[] args)
    {
        Require(IntPtr.Size == 4 && args.Length == 1, "Run with the x86 Esui.dll.");
        byte[] dll = File.ReadAllBytes(args[0]);
        Require(dll[0xf342] == 0x6a && dll[0xf343] == 1 && dll[0xf346] == 0xe8 &&
            0xf34b + BitConverter.ToInt32(dll, 0xf347) == 0xece0,
            "The professional Preview button must enter the original procedure.");
        Require(dll[0x49095] == 64 && dll[0x491a6] == 64 && dll[0x5082f] == 64,
            "Draw, mouse release and Copy must share the 64-marquee boundary.");

        var imageSize = new UIntPtr(0xc0000);
        var image = VirtualAlloc(IntPtr.Zero, imageSize, 0x3000, 0x40);
        var view = Marshal.AllocHGlobal(0x1900);
        var settings = Marshal.AllocHGlobal(0x80);
        var regions = new IntPtr[64];
        Require(image != IntPtr.Zero, "Could not map the native routines.");
        try
        {
            Marshal.Copy(new byte[0x1900], 0, view, 0x1900);
            Marshal.Copy(new byte[0x80], 0, settings, 0x80);
            int count = 0;
            Allocate allocate = bytes =>
            {
                Require(bytes == 0x7d6 && count < regions.Length, "Unexpected region allocation.");
                var region = Marshal.AllocHGlobal(bytes);
                Marshal.Copy(new byte[bytes], 0, region, bytes);
                regions[count++] = region;
                return region;
            };
            Copy(image, dll, 0x435b0, 0x193); // Native append to the same region list used by Scan.
            Copy(image, dll, 0x3f950, 0x136); // Native active region, traversal and select all.
            Copy(image, dll, 0x3efe0, 7);
            Copy(image, dll, 0x3fc40, 0x67);
            Marshal.WriteIntPtr(image, 0x1100, settings);
            Marshal.WriteIntPtr(image, 0x435d5, IntPtr.Add(image, 0x1100));
            // Use test allocation and zero-initialized records. No Windows or device callbacks are needed.
            byte[] jumpAllocator = {0xb8, 0, 0, 0, 0, 0xff, 0xe0};
            Array.Copy(BitConverter.GetBytes(Marshal.GetFunctionPointerForDelegate(allocate).ToInt32()), 0, jumpAllocator, 1, 4);
            Marshal.Copy(jumpAllocator, 0, IntPtr.Add(image, 0xa89a5), jumpAllocator.Length);
            Marshal.Copy(new byte[] {0xc2, 0x04, 0x00}, 0, IntPtr.Add(image, 0x40890), 3);
            Require(FlushInstructionCache(GetCurrentProcess(), image, imageSize), "Could not prepare native replay.");
            var append = Method<NativeArgument>(image, 0x435b0);
            var setActive = Method<NativeArgument>(image, 0x3f950);
            var active = Method<NativeCall>(image, 0x3efe0);
            var first = Method<NativeCall>(image, 0x3f990);
            var next = Method<NativeArgument>(image, 0x3fa30);
            var selectAll = Method<NativeCall>(image, 0x3fc40);
            var selected = Method<NativeCall>(image, 0x3fc70);
            var total = Method<NativeCall>(image, 0x3fca0);
            for (int index = 0; index < 64; index++)
            {
                // Give each slot a different right edge, using the native per-region data copied by append.
                Marshal.WriteInt32(view, 0xfd8, 100 + index);
                append(view, 0);
                Require(total(view) == index + 1 && selected(view) == 1, "Native counts diverged.");
            }
            Require(setActive(view, 50) == 1 && active(view) == regions[50].ToInt32(),
                "A region beyond the original limit could not be made active.");
            Require(selectAll(view) == 1 && selected(view) == 64, "Select All did not include 64 regions.");
            int current = first(view);
            for (int index = 0; index < 64; index++)
            {
                Require(current == regions[index].ToInt32() &&
                    Marshal.ReadInt32(regions[index], 0x10) == 100 + index,
                    "Native scan order or per-region data changed.");
                current = next(view, current);
            }
            Require(current == 0, "Unexpected 65th list entry.");
            GC.KeepAlive(allocate);
            Console.WriteLine("Verified original Preview command and native selection and traversal of 64 marquees.");
            return 0;
        }
        finally
        {
            foreach (var region in regions)
                if (region != IntPtr.Zero) Marshal.FreeHGlobal(region);
            Marshal.FreeHGlobal(settings);
            Marshal.FreeHGlobal(view);
            VirtualFree(image, UIntPtr.Zero, 0x8000);
        }
    }
}
