using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Collections.Generic;

// Minimal bindings for the WIA 1.0 compatibility interface in the Windows SDK.
[ComImport, Guid("5EB2502A-8CF1-11D1-BF92-0060081ED811"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IWiaDevMgr
{
    void EnumDeviceInfo(int flags, out IntPtr enumerator);
    void CreateDevice([MarshalAs(UnmanagedType.BStr)] string deviceId, out IWiaItem root);
}

[ComImport, Guid("4DB1AD10-3391-11D2-9A33-00C04FA36145"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IWiaItem
{
    void GetItemType(out int flags);
    void AnalyzeItem(int flags);
    void EnumChildItems(out IEnumWiaItem children);
}

[ComImport, Guid("5E8383FC-3391-11D2-9A33-00C04FA36145"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IEnumWiaItem
{
    [PreserveSig] int Next(uint count, out IWiaItem item, out uint fetched);
    void Skip(uint count);
    void Reset();
    void Clone(out IEnumWiaItem copy);
    void GetCount(out uint count);
}

[StructLayout(LayoutKind.Sequential)]
internal struct PropertySpec
{
    public uint Kind;
    public IntPtr Id;
}

[StructLayout(LayoutKind.Sequential)]
internal struct CountedPointer
{
    public uint Count;
    public IntPtr Pointer;
}

[StructLayout(LayoutKind.Explicit)]
internal struct PropertyVariant
{
    [FieldOffset(0)] public ushort Type;
    [FieldOffset(8)] public int Number;
    [FieldOffset(8)] public IntPtr Pointer;
    // Maintains the native union size on both x86 and x64.
    [FieldOffset(8)] private CountedPointer countedPointer;
}

[ComImport, Guid("98B5E8A0-29CC-491A-AAC0-E6DB4FDCCEB6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IWiaPropertyStorage
{
    [PreserveSig] int ReadMultiple(uint count,
        [In, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 0)] PropertySpec[] specs,
        [Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 0)] PropertyVariant[] values);
    void WriteMultiple(uint count,
        [In, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 0)] PropertySpec[] specs,
        [In, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 0)] PropertyVariant[] values, uint firstId);
}

[StructLayout(LayoutKind.Sequential)]
internal struct WiaTransferInfo
{
    public uint Size, Section, BufferSize;
    public int DoubleBuffer;
    public uint Reserved1, Reserved2, Reserved3;
}

[ComVisible(true), Guid("A558A866-A5B0-11D2-A08F-00C04F72DC3C"),
 InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IWiaDataCallback
{
    [PreserveSig] int BandedDataCallback(int message, int status, int percent, int offset,
        int length, int reserved, int bufferLength, IntPtr buffer);
}

[ComImport, Guid("A6CEF998-A5B0-11D2-A08F-00C04F72DC3C"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IWiaDataTransfer
{
    [PreserveSig] int GetData(IntPtr medium, IWiaDataCallback callback);
    [PreserveSig] int GetBandedData(ref WiaTransferInfo info, IWiaDataCallback callback);
}

internal static class BandedWia
{
    private const int FormatId = 4106, MediumId = 4108;
    private const int HorizontalBedSize = 3074, VerticalBedSize = 3075;
    private const int DocumentHandlingCapabilities = 3086, Flatbed = 2;
    private const int BitsPerPixel = 4104, BufferSize = 4118;
    private const int XResolution = 6147, YResolution = 6148, XPosition = 6149,
        YPosition = 6150, XExtent = 6151, YExtent = 6152;
    private const int CallbackMedium = 128, MaxFileBytes = 112 * 1024 * 1024;
    private static readonly Guid Bmp = new Guid(CaptureV550.Bmp);

    [DllImport("ole32.dll")]
    private static extern int PropVariantClear(ref PropertyVariant value);

    internal static void Capture(string deviceId, CaptureV550.Geometry requested, string target,
        Stopwatch clock, Action<object> publish, Func<bool> canceled)
    {
        var manager = (IWiaDevMgr)Activator.CreateInstance(
            Type.GetTypeFromCLSID(new Guid("A1F4E726-8CF1-11D1-BF92-0060081ED811"), true));
        IWiaItem root = null, item = null;
        IEnumWiaItem items = null;
        try
        {
            manager.CreateDevice(deviceId, out root);
            long connectMs = clock.ElapsedMilliseconds;
            var rootProperties = (IWiaPropertyStorage)root;
            root.EnumChildItems(out items);
            uint count;
            items.GetCount(out count);
            if (count != 1 || (ReadInt(rootProperties, DocumentHandlingCapabilities) & Flatbed) == 0)
                throw new InvalidOperationException("Expected the V550 flatbed with one acquisition item.");
            Marshal.ThrowExceptionForHR(items.Next(1, out item, out count));
            if (count != 1)
                throw new InvalidOperationException("Could not open the V550 acquisition item.");
            var props = (IWiaPropertyStorage)item;
            if (ReadInt(props, BitsPerPixel) != 24)
                throw new InvalidOperationException("Banded preview requires 24-bit RGB.");
            long maxWidth = (long)ReadInt(rootProperties, HorizontalBedSize) * requested.dpi_x / 1000;
            long maxHeight = (long)ReadInt(rootProperties, VerticalBedSize) * requested.dpi_y / 1000;
            if (requested.width == 0) requested.width = checked((int)maxWidth);
            if (requested.height == 0) requested.height = checked((int)maxHeight);
            if ((long)requested.x + requested.width > maxWidth ||
                (long)requested.y + requested.height > maxHeight ||
                (long)requested.width * requested.height > CaptureV550.MaxPreviewPixels ||
                40 + (((long)requested.width * 3 + 3) & ~3L) * requested.height > MaxFileBytes)
                throw new ArgumentException("The requested area is outside the available preview dimensions.");

            var original = Geometry(props);
            Guid originalFormat = ReadGuid(props, FormatId);
            int originalMedium = ReadInt(props, MediumId);
            int bufferSize = ReadInt(props, BufferSize);
            if (bufferSize <= 0 || bufferSize > 1024 * 1024)
                throw new InvalidDataException("Unexpected WIA buffer size.");
            var transfer = (IWiaDataTransfer)item;
            var temp = target + ".part";
            var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.Read);
            try
            {
                var callback = new BandReceiver(stream, publish, clock, canceled);
                using (stream)
                {
                    try
                    {
                        SetGeometry(props, requested);
                        SetMedia(props, Bmp, CallbackMedium);
                        if (!Geometry(props).Matches(requested) || ReadInt(props, MediumId) != CallbackMedium)
                            throw new InvalidOperationException("The driver did not apply banded capture settings.");
                        publish(new { kind = "start", geometry = requested, connect_ms = connectMs,
                            elapsed_ms = clock.ElapsedMilliseconds, path = temp });
                        var info = new WiaTransferInfo {
                            Size = (uint)Marshal.SizeOf(typeof(WiaTransferInfo)),
                            BufferSize = (uint)bufferSize,
                            DoubleBuffer = 1
                        };
                        if (canceled != null && canceled()) throw new OperationCanceledException();
                        int result = transfer.GetBandedData(ref info, callback);
                        if (callback.Failure != null) throw callback.Failure;
                        if (callback.Canceled || (canceled != null && canceled()))
                            throw new OperationCanceledException();
                        Marshal.ThrowExceptionForHR(result);
                        if (result != 0) throw new InvalidOperationException("WIA ended the transfer early.");
                    }
                    finally
                    {
                        try { SetMedia(props, originalFormat, originalMedium); }
                        finally { SetGeometry(props, original); }
                        if (!Geometry(props).Matches(original) || ReadInt(props, MediumId) != originalMedium ||
                            ReadGuid(props, FormatId) != originalFormat)
                            throw new InvalidOperationException("WIA did not restore the original session settings.");
                    }
                    VerifyDib(stream, callback, requested);
                }
                SaveBitmap(temp, target);
                publish(new { kind = "complete", elapsed_ms = clock.ElapsedMilliseconds,
                    pixel_bands = callback.Bands - 1, geometry = requested, path = target, properties_restored = true });
            }
            finally
            {
                if (File.Exists(temp)) File.Delete(temp);
            }
        }
        finally
        {
            if (item != null) Marshal.FinalReleaseComObject(item);
            if (items != null) Marshal.FinalReleaseComObject(items);
            if (root != null) Marshal.FinalReleaseComObject(root);
            Marshal.FinalReleaseComObject(manager);
        }
    }

    private static void VerifyDib(FileStream stream, BandReceiver callback, CaptureV550.Geometry geometry)
    {
        if (callback.Bands < 2 || stream.Length < 40)
            throw new InvalidDataException("WIA returned no complete bitmap.");
        var header = new byte[40];
        stream.Position = 0;
        if (stream.Read(header, 0, header.Length) != header.Length ||
            BitConverter.ToInt32(header, 0) != 40 || BitConverter.ToInt32(header, 4) != geometry.width ||
            Math.Abs((long)BitConverter.ToInt32(header, 8)) != geometry.height ||
            BitConverter.ToUInt16(header, 12) != 1 || BitConverter.ToUInt16(header, 14) != 24 ||
            BitConverter.ToUInt32(header, 16) != 0 || BitConverter.ToUInt32(header, 32) != 0)
            throw new InvalidDataException("WIA returned an unexpected bitmap header.");
        int stride = (geometry.width * 3 + 3) & ~3;
        if (40 + (long)stride * geometry.height != callback.ContiguousBytes)
            throw new InvalidDataException("WIA returned a bitmap with missing pixel data.");
    }

    private static void SaveBitmap(string source, string target)
    {
        var pending = target + ".saving";
        using (var input = File.OpenRead(source))
        {
            var file = new FileStream(pending, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            try
            {
                using (var writer = new BinaryWriter(file))
                {
                    writer.Write((ushort)0x4D42);
                    writer.Write(checked((uint)input.Length + 14));
                    writer.Write(0);
                    writer.Write(54);
                    writer.Flush();
                    input.CopyTo(file);
                }
                File.Move(pending, target);
            }
            finally
            {
                if (File.Exists(pending)) File.Delete(pending);
            }
        }
    }

    private static CaptureV550.Geometry Geometry(IWiaPropertyStorage props)
    {
        return new CaptureV550.Geometry {
            dpi_x = ReadInt(props, XResolution), dpi_y = ReadInt(props, YResolution),
            x = ReadInt(props, XPosition), y = ReadInt(props, YPosition),
            width = ReadInt(props, XExtent), height = ReadInt(props, YExtent)
        };
    }

    private static void SetGeometry(IWiaPropertyStorage props, CaptureV550.Geometry g)
    {
        Write(props, new[] { XPosition, YPosition }, Number(0), Number(0));
        Write(props, new[] { XResolution, YResolution }, Number(g.dpi_x), Number(g.dpi_y));
        Write(props, new[] { XExtent, YExtent }, Number(g.width), Number(g.height));
        Write(props, new[] { XPosition, YPosition }, Number(g.x), Number(g.y));
    }

    private static int ReadInt(IWiaPropertyStorage props, int id)
    {
        var value = Read(props, id);
        try
        {
            if (value.Type != 3) throw new InvalidDataException("Expected a WIA integer: " + id);
            return value.Number;
        }
        finally { PropVariantClear(ref value); }
    }

    private static Guid ReadGuid(IWiaPropertyStorage props, int id)
    {
        var value = Read(props, id);
        try
        {
            if (value.Type != 72 || value.Pointer == IntPtr.Zero)
                throw new InvalidDataException("Expected a WIA GUID: " + id);
            return (Guid)Marshal.PtrToStructure(value.Pointer, typeof(Guid));
        }
        finally { PropVariantClear(ref value); }
    }

    private static PropertyVariant Read(IWiaPropertyStorage props, int id)
    {
        var values = new PropertyVariant[1];
        int result = props.ReadMultiple(1, new[] { Spec(id) }, values);
        if (result == 0) return values[0];
        PropVariantClear(ref values[0]);
        Marshal.ThrowExceptionForHR(result);
        throw new InvalidOperationException("Missing WIA property " + id + ".");
    }

    private static void SetMedia(IWiaPropertyStorage props, Guid format, int medium)
    {
        var pointer = Marshal.AllocCoTaskMem(16);
        try
        {
            Marshal.StructureToPtr(format, pointer, false);
            Write(props, new[] { FormatId, MediumId },
                new PropertyVariant { Type = 72, Pointer = pointer }, Number(medium));
        }
        finally { Marshal.FreeCoTaskMem(pointer); }
    }

    private static PropertySpec Spec(int id)
    {
        return new PropertySpec { Kind = 1, Id = new IntPtr(id) };
    }

    private static PropertyVariant Number(int n)
    {
        return new PropertyVariant { Type = 3, Number = n };
    }

    private static void Write(IWiaPropertyStorage props, int[] ids, params PropertyVariant[] values)
    {
        props.WriteMultiple((uint)ids.Length, Array.ConvertAll(ids, Spec), values, 4098);
    }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    private sealed class BandReceiver : IWiaDataCallback
    {
        private readonly FileStream stream;
        private readonly Action<object> publish;
        private readonly Stopwatch clock;
        private readonly Func<bool> canceled;
        private readonly List<Tuple<int, int>> ranges = new List<Tuple<int, int>>();
        public Exception Failure { get; private set; }
        public int Bands { get; private set; }
        public bool Canceled { get; private set; }

        public int ContiguousBytes
        {
            get
            {
                ranges.Sort((a, b) => a.Item1.CompareTo(b.Item1));
                int end = 0;
                foreach (var range in ranges)
                {
                    if (range.Item1 > end) break;
                    end = Math.Max(end, range.Item2);
                }
                return end;
            }
        }

        public BandReceiver(FileStream stream, Action<object> publish, Stopwatch clock, Func<bool> canceled)
        {
            this.stream = stream;
            this.publish = publish;
            this.clock = clock;
            this.canceled = canceled;
        }

        public int BandedDataCallback(int message, int status, int percent, int offset,
            int length, int reserved, int bufferLength, IntPtr buffer)
        {
            try
            {
                if (canceled != null && canceled())
                {
                    Canceled = true;
                    return 1;
                }
                if (message == 2)
                {
                    if (offset < 0 || length <= 0 || length > bufferLength || buffer == IntPtr.Zero ||
                        (long)offset + length > MaxFileBytes)
                        throw new InvalidDataException("Invalid WIA image band.");
                    byte[] data = new byte[length];
                    Marshal.Copy(buffer, data, 0, length);
                    stream.Position = offset;
                    stream.Write(data, 0, length);
                    stream.Flush();
                    ranges.Add(Tuple.Create(offset, offset + length));
                    Bands++;
                    publish(new { kind = "data", message, status, percent, offset, length,
                        elapsed_ms = clock.ElapsedMilliseconds,
                        bytes = canceled == null ? null : Convert.ToBase64String(data) });
                }
                else
                {
                    publish(new { kind = "status", message, status, percent, offset, length,
                        elapsed_ms = clock.ElapsedMilliseconds });
                }
                return 0;
            }
            catch (Exception error)
            {
                Failure = error;
                return Marshal.GetHRForException(error);
            }
        }
    }
}
