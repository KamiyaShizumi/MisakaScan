using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

// Runs the patched call targets with Win32 callbacks without loading Epson drivers.
internal static class UnifiedPreviewHooks
{
    [DllImport("kernel32.dll")] static extern IntPtr VirtualAlloc(IntPtr p, UIntPtr bytes, int how, int mode);
    [DllImport("kernel32.dll")] static extern bool VirtualFree(IntPtr p, UIntPtr bytes, int how);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int Run();
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int Module(IntPtr path);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int FileName(int h, IntPtr path, int capacity);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate IntPtr CopyText(IntPtr to, IntPtr from);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Format(IntPtr to, IntPtr format, uint hwnd);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int Launch(int owner, int operation, IntPtr file, IntPtr args, int dir, int show);

    static void Assert(bool ok) { if (!ok) throw new InvalidOperationException("Unexpected unified preview hook behavior."); }

    static int Main(string[] args)
    {
        Assert(IntPtr.Size == 4 && args.Length == 1);
        var source = File.ReadAllBytes(args[0]);
        var ptr = VirtualAlloc(IntPtr.Zero, new UIntPtr(0xc0000), 0x3000, 0x40);
        Assert(ptr != IntPtr.Zero);
        try
        {
            Action<int, byte[]> copy = (off, data) => Marshal.Copy(data, 0, IntPtr.Add(ptr, off), data.Length);
            Action<int, Delegate> api = (off, callback) =>
                Marshal.WriteIntPtr(IntPtr.Add(ptr, off), Marshal.GetFunctionPointerForDelegate(callback));
            var sample = Encoding.ASCII.GetBytes(@"C:\MISAKA Test\Escndv.exe" + "\0");
            bool standalone = true;
            int launches = 0;
            Module module = name =>
            {
                Assert(Marshal.PtrToStringAnsi(name) == "Escndv.exe");
                return standalone ? 123 : 0;
            };
            FileName nameOf = (handle, path, capacity) =>
            {
                Assert(handle == 123 && capacity == 260);
                Marshal.Copy(sample, 0, path, sample.Length);
                return sample.Length - 1;
            };
            CopyText append = (dest, from) =>
            {
                byte[] value = Encoding.ASCII.GetBytes(Marshal.PtrToStringAnsi(from) + "\0");
                Marshal.Copy(value, 0, dest, value.Length);
                return dest;
            };
            Format format = (dest, pattern, hwnd) => {
                Assert(Marshal.PtrToStringAnsi(pattern) == "preview %u" && hwnd == 42);
                byte[] value = Encoding.ASCII.GetBytes("preview 42\0");
                Marshal.Copy(value, 0, dest, value.Length);
                return value.Length - 1;
            };
            Launch launch = (owner, operation, file, arguments, dir, show) =>
            {
                Assert(owner == 42 && operation == 0 && dir == 0 && show == 1);
                Assert(Marshal.PtrToStringAnsi(file) == @"C:\MISAKA Test\MisakaScanTools\MisakaScanLauncher.exe");
                Assert(Marshal.PtrToStringAnsi(arguments) == "preview 42");
                launches++;
                return 33;
            };
            int patch = 0xf342;
            Assert(source[patch] == 0xe8);
            int entry = patch + 5 + BitConverter.ToInt32(source, patch + 1);
            Assert(entry >= 0xbe8ed && entry < 0xbf000);
            Marshal.Copy(source, entry, IntPtr.Add(ptr, entry), 0xbf000 - entry);
            api(0xbf214, module);
            api(0xbf2b0, nameOf);
            api(0xbf2b4, append);
            api(0xbf414, format);
            api(0xbf2d0, launch);
            // Model the original call target for third-party TWAIN hosts.
            copy(0xece0, new byte[] { 0xb8, 0x37, 0x13, 0, 0, 0xc2, 4, 0 });
            byte[] wrapper = {0x56, 0x6a, 42, 0x5e, 0xe8, 0, 0, 0, 0, 0x5e, 0xc3};
            Array.Copy(BitConverter.GetBytes(entry - 0x1009), 0, wrapper, 5, 4);
            copy(0x1000, wrapper);
            var run = (Run)Marshal.GetDelegateForFunctionPointer(IntPtr.Add(ptr, 0x1000), typeof(Run));
            Assert(run() == 33 && launches == 1);
            Console.WriteLine("Verified Preview launch.");
            standalone = false;
            Assert(run() == 0x1337 && launches == 1);
            GC.KeepAlive(module);
            GC.KeepAlive(nameOf);
            GC.KeepAlive(append);
            GC.KeepAlive(format);
            GC.KeepAlive(launch);
            Console.WriteLine("Verified Preview launch and third-party TWAIN fallback.");
            return 0;
        }
        finally { VirtualFree(ptr, UIntPtr.Zero, 0x8000); }
    }
}
