using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

// x86 Esui.dll FFmt protocol for Epson Scan 3.9.2.4.
public static class PngScanPlugin
{
    private const int DisplayName = 0x40, FormatName = 0x80, HasSettings = 0xc0;
    private const int OwnerWindow = 0x308, SetPagePolicy = 0x30c, Output = 0x420;
    private const int Extension = 0x104, ImageData = 0x10c, HasProfile = 0x116, ProfilePath = 0x118;
    private const int UnsupportedImage = 0xd1, UnsupportedOperation = 0xd3, WriteFailed = 0xcd;
    private const int MaxProfileBytes = 16 * 1024 * 1024;

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int ConfigurePages(int append, int pagesPerFile);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int MessageBoxW(IntPtr window, string text, string caption, uint type);
    [DllImport("kernel32.dll")]
    private static extern ushort GetUserDefaultUILanguage();
    [DllImport("mscms.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern IntPtr OpenColorProfileW(ref ProfileSource source, uint access, uint share, uint creation);
    [DllImport("mscms.dll", ExactSpelling = true)]
    private static extern bool GetColorProfileFromHandle(IntPtr profile, [Out] byte[] data, ref uint size);
    [DllImport("mscms.dll", ExactSpelling = true)]
    private static extern bool CloseColorProfile(IntPtr profile);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ProfileSource
    {
        public uint Type;
        public string Path;
        public uint Bytes;
    }

    private static readonly object Gate = new object();
    private static readonly Dictionary<IntPtr, Scan> Scans = new Dictionary<IntPtr, Scan>();

    private sealed class Scan
    {
        public int Width, Height, Depth, Components, DpiX, DpiY;
        public byte[] Profile;
        public PngScanWriter Writer;
    }

    public static int Dispatch(int operation, IntPtr context, IntPtr argument)
    {
        if (context == IntPtr.Zero) return UnsupportedOperation;
        lock (Gate)
        {
            try { return Execute(operation & 0xffff, context, argument); }
            catch (Exception error)
            {
                // The native caller expects a short error code and invokes operation 7 on failure.
                try { Cancel(context); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
                if (error is OutOfMemoryException) return 0xffff;
            }
        }
        // Esui displays its own alert for preflight errors (operation 9).
        IntPtr owner = Marshal.ReadIntPtr(context, OwnerWindow);
        if (operation >= 2 && operation <= 6 && owner != IntPtr.Zero)
        {
            string text = (GetUserDefaultUILanguage() & 0x3ff) == 4
                ? "无法保存 PNG 扫描图像。请检查保存位置和可用空间。"
                : "Could not save the PNG scan. Check the destination and available disk space.";
            MessageBoxW(owner, text, "PNG", 0x10);
        }
        return WriteFailed;
    }

    private static int Execute(int operation, IntPtr context, IntPtr argument)
    {
        IntPtr output = Marshal.ReadIntPtr(context, Output);
        switch (operation)
        {
            case 0: // Describe the format in the existing File Save Settings dialog.
                if (output == IntPtr.Zero) return UnsupportedOperation;
                WriteAscii(context, DisplayName, "PNG (*.png)");
                WriteAscii(context, FormatName, "PNG");
                Marshal.WriteByte(context, HasSettings, 0);
                Marshal.WriteByte(context, HasSettings + 1, 0);
                WriteAscii(output, Extension, "png");
                for (int i = 0x110; i <= 0x114; i++) Marshal.WriteByte(output, i, 0);
                IntPtr callback = Marshal.ReadIntPtr(context, SetPagePolicy);
                if (callback != IntPtr.Zero)
                    ((ConfigurePages)Marshal.GetDelegateForFunctionPointer(callback, typeof(ConfigurePages)))(0, 1);
                return 0;
            case 1: // No additional format options.
            case 3: // The supported formats have no separate palette.
            case 8:
                return 0;
            case 2: // Full image geometry. The host may choose the output filename next.
                return SetImage(context, Info(output));
            case 4: // The final filename is available. Start the PNG stream.
                Scan scan = Scans[context];
                CloseWriter(scan, false);
                scan.Writer = new PngScanWriter(Marshal.PtrToStringAnsi(output), scan.Width, scan.Height,
                    scan.Depth, scan.Components, scan.DpiX, scan.DpiY, scan.Profile);
                return 0;
            case 5: // Write a band of borrowed pixels from the host.
                WriteBand(Scans[context], Info(output));
                return 0;
            case 6: // Finish the current image. Keep the profile for subsequent selections.
                CloseWriter(Scans[context], true);
                return 0;
            case 7:
                Cancel(context);
                return 0;
            case 9:
                return Preflight(context, output, argument);
            case 11:
                if (argument != IntPtr.Zero) Marshal.WriteByte(argument, 0);
                return 0;
            default:
                return UnsupportedOperation;
        }
    }

    private static int SetImage(IntPtr context, IntPtr info)
    {
        Scan scan = GetScan(context);
        CloseWriter(scan, false);
        scan.DpiX = Marshal.ReadInt32(info, 0);
        scan.DpiY = Marshal.ReadInt32(info, 4);
        scan.Width = Marshal.ReadInt32(info, 8);
        scan.Height = Marshal.ReadInt32(info, 12);
        scan.Components = Marshal.ReadInt32(info, 0x10);
        int bits = Marshal.ReadInt32(info, 0x24);
        int kind = Marshal.ReadInt32(info, 0x2c);
        if (scan.Width <= 0 || scan.Height <= 0 || Marshal.ReadInt32(info, 0x30) != 0)
            return UnsupportedImage;
        if (kind == 0 && scan.Components == 1 && bits == 1 ||
            kind == 1 && scan.Components == 1 && (bits == 8 || bits == 16) ||
            kind == 2 && scan.Components == 3 && (bits == 24 || bits == 48))
        {
            scan.Depth = bits / scan.Components;
            return 0;
        }
        return UnsupportedImage;
    }

    private static int Preflight(IntPtr context, IntPtr output, IntPtr result)
    {
        if (output == IntPtr.Zero) return UnsupportedOperation;
        Scan scan = GetScan(context);
        scan.Profile = Marshal.ReadByte(output, HasProfile) == 1
            ? ReadProfile(Marshal.ReadIntPtr(output, ProfilePath))
            : null;
        // Operation 9 estimates disk space from pre-scan metadata. The final
        // image format is validated in operation 2, just before opening the encoder.
        if (result != IntPtr.Zero)
        {
            long estimate = EstimateOutput(Marshal.ReadIntPtr(output, ImageData), scan.Profile);
            Marshal.WriteInt16(result, 0, 0);
            Marshal.WriteInt64(result, 8, 0); // PNG stages the file on the destination drive.
            Marshal.WriteInt64(result, 16, estimate);
            Marshal.WriteInt64(result, 24, 0);
            Marshal.WriteInt64(result, 32, 0);
        }
        return 0;
    }

    private static Scan GetScan(IntPtr context)
    {
        Scan scan;
        if (!Scans.TryGetValue(context, out scan))
        {
            scan = new Scan();
            Scans.Add(context, scan);
        }
        return scan;
    }

    private static long EstimateOutput(IntPtr info, byte[] profile)
    {
        if (info == IntPtr.Zero) return 0;
        int width = Marshal.ReadInt32(info, 8);
        int height = Marshal.ReadInt32(info, 12);
        int bits = Marshal.ReadInt32(info, 0x24);
        if (width <= 0 || height <= 0 || width > 30000 || height > 30000 || bits <= 0 || bits > 48)
            return 0;
        long bytes = ((width * (long)bits + 7) / 8 + 1) * height;
        return bytes + bytes / 100 + 1024 + (profile == null ? 0 : profile.Length * 2L);
    }

    private static byte[] ReadProfile(IntPtr pathPointer)
    {
        string path = Marshal.PtrToStringAnsi(pathPointer);
        if (String.IsNullOrWhiteSpace(path)) return null;
        var source = new ProfileSource { Type = 1, Path = path, Bytes = (uint)(path.Length + 1) * 2 };
        IntPtr profile = OpenColorProfileW(ref source, 1, 1, 3);
        if (profile == IntPtr.Zero) return null;
        try
        {
            uint size = 0;
            GetColorProfileFromHandle(profile, null, ref size);
            if (size < 128 || size > MaxProfileBytes) return null;
            var bytes = new byte[size];
            return GetColorProfileFromHandle(profile, bytes, ref size) && size == bytes.Length ? bytes : null;
        }
        finally { CloseColorProfile(profile); }
    }

    private static void WriteBand(Scan scan, IntPtr band)
    {
        var writer = scan.Writer;
        int count = Marshal.ReadInt32(band, 0x0c);
        if (count == 0) return;
        int stride = scan.Depth == 1 ? Marshal.ReadInt32(band, 4) : (writer.RowBytes + 3) & ~3;
        IntPtr pixels = Marshal.ReadIntPtr(band, 0x1c);
        if (pixels == IntPtr.Zero || Marshal.ReadInt32(band, 8) != scan.Width ||
            stride < writer.RowBytes || count < 0 || count > scan.Height - writer.Rows)
            throw new InvalidDataException("Invalid scan band.");
        for (int y = 0; y < count; y++)
            writer.WriteRow(IntPtr.Add(pixels, checked(y * stride)), false);
    }

    private static void CloseWriter(Scan scan, bool complete)
    {
        var writer = scan.Writer;
        scan.Writer = null;
        if (writer == null)
        {
            if (complete) throw new InvalidDataException("No PNG scan is open.");
            return;
        }
        using (writer)
        {
            if (complete) writer.Complete();
        }
    }

    private static void Cancel(IntPtr context)
    {
        Scan scan;
        if (!Scans.TryGetValue(context, out scan)) return;
        Scans.Remove(context);
        CloseWriter(scan, false);
    }

    private static IntPtr Info(IntPtr output)
    {
        if (output == IntPtr.Zero) throw new ArgumentNullException("output");
        IntPtr info = Marshal.ReadIntPtr(output, ImageData);
        if (info == IntPtr.Zero) throw new InvalidDataException("Missing scan image data.");
        return info;
    }

    private static void WriteAscii(IntPtr target, int offset, string text)
    {
        byte[] bytes = Encoding.ASCII.GetBytes(text + "\0");
        Marshal.Copy(bytes, 0, IntPtr.Add(target, offset), bytes.Length);
    }
}
