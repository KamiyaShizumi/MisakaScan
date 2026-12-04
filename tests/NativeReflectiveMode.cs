using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;

internal static class NativeReflectiveMode
{
    private static readonly IntPtr Key = new IntPtr(73);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern IntPtr LoadLibraryExW(string path, IntPtr reserved, int flags);

    [DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern bool VirtualProtect(IntPtr pointer, UIntPtr length, uint access, out uint previous);

    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate int RestoreProfile(IntPtr self, IntPtr key, int mode, IntPtr settings);

    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate int RestorePreview(IntPtr registry, IntPtr settings);

    [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
    private delegate byte SelectSource(IntPtr scanner, int operation, int source);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int OpenKey(IntPtr root, IntPtr path, int options, int access, out IntPtr result);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int CloseKey(IntPtr key);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int QueryValue(IntPtr key, IntPtr name, IntPtr reserved,
                                    IntPtr type, IntPtr data, IntPtr length);

    private static T Function<T>(IntPtr image, int rva) where T : class
    {
        return (T)(object)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(image, rva), typeof(T));
    }

    private static void Require(bool result, string message)
    {
        if (!result) throw new InvalidOperationException(message);
    }

    private static IntPtr ReplaceImport(IntPtr image, int rva, IntPtr value)
    {
        IntPtr address = IntPtr.Add(image, rva);
        uint previous, ignored;
        UIntPtr length = new UIntPtr((uint)IntPtr.Size);
        Require(VirtualProtect(address, length, 4, out previous), "Cannot open test import slot.");
        IntPtr old = Marshal.ReadIntPtr(address);
        Marshal.WriteIntPtr(address, value);
        Require(VirtualProtect(address, length, previous, out ignored), "Cannot restore test import protection.");
        return old;
    }

    private static void TestSourceRouting(IntPtr ui)
    {
        var select = Function<SelectSource>(ui, 0x91f30);
        int calls = 0;
        int received = -1;
        SelectSource downstream = delegate(IntPtr scanner, int operation, int source) {
            calls++;
            received = source;
            return 37;
        };

        IntPtr table = Marshal.AllocHGlobal(0x1c);
        IntPtr child = Marshal.AllocHGlobal(4);
        IntPtr scannerInterface = Marshal.AllocHGlobal(8);
        try
        {
            Marshal.WriteIntPtr(table, 0x18, Marshal.GetFunctionPointerForDelegate(downstream));
            Marshal.WriteIntPtr(child, table);
            Marshal.WriteIntPtr(scannerInterface, 4, child);
            Require(select(scannerInterface, 0, 912) == 37 && received == 912, "Source query was blocked.");
            Require(select(scannerInterface, 3, 0) == 37 && received == 0, "Flatbed selection was blocked.");
            foreach (int code in new[] { 0x20000, 0x20001, 0x20002, 0x20003, 0x20004, 0x30000 })
                Require(select(scannerInterface, 3, code) == 0, "A non-flatbed source succeeded.");
            Require(calls == 2, "The driver received a transmission request.");
            Marshal.WriteIntPtr(scannerInterface, 4, IntPtr.Zero);
            Require(select(scannerInterface, 3, 0) == 0, "Disconnected scanner handling changed.");
        }
        finally
        {
            GC.KeepAlive(downstream);
            Marshal.FreeHGlobal(scannerInterface);
            Marshal.FreeHGlobal(child);
            Marshal.FreeHGlobal(table);
        }
    }

    private static void TestSettings(IntPtr ui)
    {
        var restoreProfile = Function<RestoreProfile>(ui, 0x65e30);
        var restorePreview = Function<RestorePreview>(ui, 0x66bf0);
        IntPtr state = Marshal.AllocHGlobal(0x100);
        IntPtr registry = Marshal.AllocHGlobal(8);
        var values = new Dictionary<string, int> {
            { "Document Type", 2 }, { "Document Source", 4 },
            { "Preview MatType", 2 }, { "DTR Holder Type", 4 },
            { "Resolution", 600 }, { "Active Mode", 3 }, { "Normal Rotation", 180 },
        };
        var queried = new HashSet<string>();
        OpenKey open = delegate(IntPtr root, IntPtr path, int options, int access, out IntPtr result) {
            result = Key;
            return 0;
        };
        CloseKey close = key => 0;
        QueryValue query = delegate(IntPtr key, IntPtr name, IntPtr reserved,
                                   IntPtr type, IntPtr data, IntPtr length) {
            if (key != Key) return 6;
            string field = Marshal.PtrToStringAnsi(name);
            queried.Add(field);
            int value;
            if (!values.TryGetValue(field, out value)) return 2;
            Marshal.WriteInt32(type, 4);
            Marshal.WriteInt32(data, value);
            Marshal.WriteInt32(length, 4);
            return 0;
        };

        IntPtr originalOpen = ReplaceImport(ui, 0xbf008, Marshal.GetFunctionPointerForDelegate(open));
        IntPtr originalClose = ReplaceImport(ui, 0xbf000, Marshal.GetFunctionPointerForDelegate(close));
        IntPtr originalQuery = ReplaceImport(ui, 0xbf004, Marshal.GetFunctionPointerForDelegate(query));
        try
        {
            foreach (int mode in new[] { 0, 1 })
            {
                for (int offset = 0; offset < 0x100; offset += 4) Marshal.WriteInt32(state, offset, 2);
                Require(restoreProfile(IntPtr.Zero, Key, mode, state) == 1, "Profile restore failed.");
                for (int offset = 0; offset < 16; offset += 4)
                    Require(Marshal.ReadInt32(state, offset) == 0, "A saved transmission selector survived.");
                Require(Marshal.ReadInt32(state, 0x14) == 600, "Saved reflective resolution was lost.");
                Require(!queried.Contains("Document Type") && !queried.Contains("Document Source"),
                    "Legacy document selectors were read.");
            }

            Marshal.WriteInt32(registry, 0, 0);
            Marshal.WriteInt32(registry, 4, 0);
            Marshal.WriteInt32(state, 0x0c, -1);
            Marshal.WriteInt16(state, 0x20, -1);
            Require(restorePreview(registry, state) == 1, "Preview restore failed.");
            Require(queried.Contains("Preview MatType") && queried.Contains("DTR Holder Type"),
                "The preview fixture did not replay saved transmission fields.");
            Require(Marshal.ReadInt32(state, 0x0c) == 0 && Marshal.ReadInt16(state, 0x20) == 0,
                "Saved preview material or film holder stayed active.");
            Require(Marshal.ReadInt32(state) == 3 && Marshal.ReadInt32(state, 0x22) == 180,
                "Saved preview mode or rotation was lost.");
        }
        finally
        {
            ReplaceImport(ui, 0xbf004, originalQuery);
            ReplaceImport(ui, 0xbf000, originalClose);
            ReplaceImport(ui, 0xbf008, originalOpen);
            GC.KeepAlive(query);
            GC.KeepAlive(close);
            GC.KeepAlive(open);
            Marshal.FreeHGlobal(registry);
            Marshal.FreeHGlobal(state);
        }
    }

    private static int Main(string[] args)
    {
        if (IntPtr.Size != 4 || args.Length != 1)
            throw new ArgumentException("Pass the packaged x86 Esui.dll.");
        IntPtr ui = LoadLibraryExW(Path.GetFullPath(args[0]), IntPtr.Zero, 0x100 | 0x800);
        Require(ui != IntPtr.Zero, "Windows could not load the packaged Esui.dll.");
        TestSourceRouting(ui);
        TestSettings(ui);
        Console.WriteLine("Flatbed routing, rejection of transmission commands and legacy settings replay passed.");
        return 0;
    }
}
