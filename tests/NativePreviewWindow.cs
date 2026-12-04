using System;
using System.IO;
using System.Runtime.InteropServices;

// Replays the packed Esui window-position branch without running Epson Scan.
internal static class NativePreviewWindow
{
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr VirtualAlloc(IntPtr address, UIntPtr size, uint allocation, uint protection);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool VirtualFree(IntPtr address, UIntPtr size, uint freeType);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool VirtualProtect(IntPtr address, UIntPtr size, uint protection, out uint previous);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr LoadLibraryExW(string name, IntPtr reserved, uint flags);
    [DllImport("kernel32.dll")]
    private static extern bool FreeLibrary(IntPtr module);
    [DllImport("kernel32.dll", CharSet = CharSet.Ansi, ExactSpelling = true)]
    private static extern IntPtr GetModuleHandleA(string name);
    [DllImport("kernel32.dll", CharSet = CharSet.Ansi, ExactSpelling = true)]
    private static extern IntPtr GetProcAddress(IntPtr module, string name);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr MonitorFromPoint(int x, int y, int flags);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern bool GetMonitorInfoA(IntPtr monitor, [In, Out] int[] info);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")]
    private static extern bool FlushInstructionCache(IntPtr process, IntPtr address, UIntPtr size);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void Restore(int[] position, int width, int height, [Out] int[] result);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate IntPtr Module(IntPtr name);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate IntPtr Address(IntPtr module, IntPtr name);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate IntPtr Monitor(int x, int y, int flags);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int Info(IntPtr monitor, IntPtr output);

    private const int Hook = 0x522af, Default = 0x522b9, Continue = 0x523d1;
    private const int Stub = 0xbe8ed, Entry = 0x1000;
    private const int ModuleSlot = 0xbf214, AddressSlot = 0xbf28c;

    private static int Main(string[] args)
    {
        Require(IntPtr.Size == 4 && args.Length == 1, "Run the x86 test with the unpacked test-build Esui.dll.");
        string path = Path.GetFullPath(args[0]);
        var data = File.ReadAllBytes(path);
        int pe = BitConverter.ToInt32(data, 0x3c);
        int text = pe + 24 + BitConverter.ToUInt16(data, pe + 20);
        var stubLength = BitConverter.ToInt32(data, text + 8) + 0x1000 - Stub;
        Require(data[Hook] == 0xe9 && BitConverter.ToInt32(data, Hook + 1) == Stub - Hook - 5 &&
            stubLength > 0 && stubLength < AddressSlot - Stub, "Expected the rebuilt window branch.");
        // Map the real PE without initializing DLLs and confirm the extended section is visible.
        IntPtr moduleImage = LoadLibraryExW(path, IntPtr.Zero, 1);
        Require(moduleImage != IntPtr.Zero, "Windows rejected the rebuilt PE.");
        try
        {
            for (int i = 0; i < stubLength; i++)
                Require(Marshal.ReadByte(moduleImage, Stub + i) == data[Stub + i], "The loader did not map the restored branch.");
        }
        finally { FreeLibrary(moduleImage); }
        var imageSize = new UIntPtr(0xc0000u);
        var image = VirtualAlloc(IntPtr.Zero, imageSize, 0x3000, 4);
        Require(image != IntPtr.Zero, "Replay allocation failed.");
        try
        {
            // Load the patched branch, then store output registers at the two original targets.
            Marshal.Copy(data, Hook, IntPtr.Add(image, Hook), 10);
            Marshal.Copy(data, Stub, IntPtr.Add(image, Stub), stubLength);
            byte[] wrapper = {
                0x55, 0x57, 0x56,                  // preserve ebp, edi, esi
                0x8b, 0x4c, 0x24, 0x10,            // ecx = position
                0x8b, 0x7c, 0x24, 0x14,            // edi = width
                0x8b, 0x44, 0x24, 0x18,            // eax = height
                0x8b, 0x74, 0x24, 0x1c,            // esi = result
                0xe9, 0x00, 0x00, 0x00, 0x00,
            };
            Array.Copy(BitConverter.GetBytes(Hook - Entry - wrapper.Length), 0, wrapper, wrapper.Length - 4, 4);
            Marshal.Copy(wrapper, 0, IntPtr.Add(image, Entry), wrapper.Length);
            byte[] fallback = { 0xc7, 0x06, 0xff, 0xff, 0xff, 0x7f, 0x5e, 0x5f, 0x5d, 0xc3 };
            byte[] success = {
                0x89, 0x2e, 0x89, 0x4e, 0x04, 0x89, 0x7e, 0x08, 0x89, 0x46, 0x0c, 0x5e, 0x5f, 0x5d, 0xc3
            };
            Marshal.Copy(fallback, 0, IntPtr.Add(image, Default), fallback.Length);
            Marshal.Copy(success, 0, IntPtr.Add(image, Continue), success.Length);

            var work = new[] { 0, 0, 1920, 1040 };
            var point = new int[2];
            bool available = true, useWindows = false;
            Module module = name => {
                string library = Marshal.PtrToStringAnsi(name);
                if (useWindows) return GetModuleHandleA(library);
                return library == "USER32.dll" ? new IntPtr(2) : IntPtr.Zero;
            };
            Monitor monitor = (x, y, flags) => {
                point[0] = x;
                point[1] = y;
                return flags == 2 ? new IntPtr(3) : IntPtr.Zero;
            };
            Info info = (handle, buffer) => {
                if (handle != new IntPtr(3) || Marshal.ReadInt32(buffer) != 40) return 0;
                Marshal.Copy(work, 0, IntPtr.Add(buffer, 20), work.Length);
                Marshal.WriteInt32(buffer, 36, 1);
                return 1;
            };
            Address address = (handle, name) => {
                if (useWindows) return GetProcAddress(handle, Marshal.PtrToStringAnsi(name));
                if (!available || handle != new IntPtr(2)) return IntPtr.Zero;
                string export = Marshal.PtrToStringAnsi(name);
                if (export == "MonitorFromPoint") return Marshal.GetFunctionPointerForDelegate(monitor);
                if (export == "GetMonitorInfoA") return Marshal.GetFunctionPointerForDelegate(info);
                return IntPtr.Zero;
            };
            Marshal.WriteIntPtr(image, ModuleSlot, Marshal.GetFunctionPointerForDelegate(module));
            Marshal.WriteIntPtr(image, AddressSlot, Marshal.GetFunctionPointerForDelegate(address));
            uint previous;
            Require(VirtualProtect(image, imageSize, 0x20, out previous), "Could not execute the replay.");
            Require(FlushInstructionCache(GetCurrentProcess(), image, imageSize), "Could not flush the replay.");
            var restore = (Restore)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(image, Entry), typeof(Restore));

            Expect(restore, 300, 200, 850, 500, 300, 200, 850, 500);
            Expect(restore, 9000, 7000, 850, 500, 1070, 540, 850, 500);
            Require(point[0] == 9000 && point[1] == 7000, "Saved origin must choose the nearest monitor.");
            Expect(restore, -4000, -3000, -40, 1, 0, 0, 320, 260);
            Expect(restore, Int32.MaxValue, Int32.MaxValue, Int32.MaxValue, Int32.MaxValue, 0, 0, 1920, 1040);
            work = new[] { -1600, -120, 0, 780 };
            Expect(restore, -1400, 0, 700, 600, -1400, 0, 700, 600);
            Expect(restore, -200, -700, 700, 600, -700, -120, 700, 600);
            work = new[] { 80, 50, 300, 200 };
            Expect(restore, 80, 50, 600, 440, 80, 50, 220, 150);
            work = new[] { 0, 0, 0, 1040 };
            Expect(restore, 50, 50, 600, 440, Int32.MaxValue, 0, 0, 0);
            available = false;
            Expect(restore, 50, 50, 600, 440, Int32.MaxValue, 0, 0, 0);
            useWindows = true;
            var monitorInfo = new int[10];
            monitorInfo[0] = 40;
            Require(GetMonitorInfoA(MonitorFromPoint(0, 0, 2), monitorInfo), "Could not query the current work area.");
            int width = Math.Min(600, monitorInfo[7] - monitorInfo[5]);
            int height = Math.Min(440, monitorInfo[8] - monitorInfo[6]);
            int left = Math.Max(monitorInfo[5], Math.Min(0, monitorInfo[7] - width));
            int top = Math.Max(monitorInfo[6], Math.Min(0, monitorInfo[8] - height));
            Expect(restore, 0, 0, 600, 440, left, top, width, height);
            GC.KeepAlive(module);
            GC.KeepAlive(address);
            Console.WriteLine("Packaged Esui x86 window recovery passed 9 simulated scenarios and the current Windows monitor.");
            return 0;
        }
        finally { VirtualFree(image, UIntPtr.Zero, 0x8000); }
    }

    private static void Expect(Restore restore, int x, int y, int w, int h, params int[] expected)
    {
        var result = new int[4];
        restore(new[] { x, y }, w, h, result);
        for (int i = 0; i < result.Length; i++)
            Require(result[i] == expected[i], "Window restore returned " + String.Join(",", result) +
                " instead of " + String.Join(",", expected) + ".");
    }

    private static void Require(bool pass, string message)
    {
        if (!pass) throw new InvalidOperationException(message);
    }
}
