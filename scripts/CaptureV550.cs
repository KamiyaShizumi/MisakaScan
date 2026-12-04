using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

internal static class CaptureV550
{
    internal const string Bmp = "{B96B3CAB-0728-11D3-9D7B-0000F81EF32E}";
    private const int DocumentHandlingCapabilities = 3086;
    private const int Flatbed = 2;
    private const int BitsPerPixel = 4104;
    private const int DataType = 4103;
    private const int Brightness = 6154;
    private const int Contrast = 6155;
    private const int XResolution = 6147, YResolution = 6148;
    private const int XPosition = 6149, YPosition = 6150;
    private const int XExtent = 6151, YExtent = 6152;
    internal const int MaxPreviewPixels = 36000000;

    internal sealed class Geometry
    {
        public int dpi_x { get; set; }
        public int dpi_y { get; set; }
        public int x { get; set; }
        public int y { get; set; }
        public int width { get; set; }
        public int height { get; set; }

        public bool Matches(Geometry other)
        {
            return dpi_x == other.dpi_x && dpi_y == other.dpi_y &&
                x == other.x && y == other.y && width == other.width && height == other.height;
        }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        Console.OutputEncoding = new UTF8Encoding(false);
        try
        {
            if (args.Length == 1 && (args[0] == "probe" || args[0] == "capabilities"))
            {
                WithScanner(null, null, capabilities: args[0] == "capabilities");
                return 0;
            }
            bool banded = args.Length > 0 && args[0] == "banded";
            int start = banded ? 1 : 0;
            int count = args.Length - start;
            bool streaming = banded && (count == 3 || count == 7) && args[args.Length - 1] == "--stream-stdio";
            if (streaming) count--;
            if (count != 2 && count != 6)
                throw new ArgumentException("Usage: CaptureV550.exe probe | capabilities | [banded] dpi new-image.bmp [x y width height] [--stream-stdio]");

            int dpi = Number(args[start]);
            if (dpi < 50 || dpi > 600)
                throw new ArgumentException("Choose a preview resolution from 50 to 600 DPI.");
            string target = OutputPath(args[start + 1]);
            var geometry = new Geometry { dpi_x = dpi, dpi_y = dpi };
            if (count == 6)
            {
                geometry.x = Number(args[start + 2]);
                geometry.y = Number(args[start + 3]);
                geometry.width = Number(args[start + 4]);
                geometry.height = Number(args[start + 5]);
                if (geometry.width == 0 || geometry.height == 0)
                    throw new ArgumentException("The selected area must have a positive width and height.");
            }
            WithScanner(geometry, target, banded, streaming ? ReadCancelSignal() : null);
            return 0;
        }
        catch (OperationCanceledException)
        {
            WriteJson(new { kind = "canceled", properties_restored = true });
            return 2;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine("0x{0:X8}: {1}", error.HResult, error.Message);
            return 1;
        }
    }

    private static int Number(string value)
    {
        int result;
        if (!Int32.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out result))
            throw new ArgumentException("Invalid scan value: " + value);
        return result;
    }

    private static string OutputPath(string path)
    {
        var executableFolder = new DirectoryInfo(AppDomain.CurrentDomain.BaseDirectory);
        bool bundled = File.Exists(Path.Combine(executableFolder.FullName, "MisakaScanLauncher.exe"));
        var output = bundled ? new DirectoryInfo(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Misaka Scan", "Scans")) : executableFolder;
        if (!bundled && (output.Name != "output" || output.Parent.Name != ".agent-work"))
            throw new IOException("Run this program from the project's .agent-work\\output directory.");
        var full = Path.GetFullPath(path);
        if (!full.StartsWith(output.FullName.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase) ||
            !String.Equals(Path.GetExtension(full), ".bmp", StringComparison.OrdinalIgnoreCase) ||
            full.IndexOf(':', 2) >= 0)
            throw new IOException("Choose a BMP destination inside the Misaka Scan output directory.");
        var parent = Path.GetDirectoryName(full);
        if (!Directory.Exists(parent) || File.Exists(full))
            throw new IOException("The output folder must exist and the BMP must be new.");
        for (var folder = new DirectoryInfo(parent); folder != null; folder = folder.Parent)
            if ((folder.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Linked output paths are unsupported: " + folder.FullName);
        return full;
    }

    private sealed class CancelSignal
    {
        public volatile bool Requested;
    }

    private static Func<bool> ReadCancelSignal()
    {
        if (!Console.IsInputRedirected)
            throw new ArgumentException("--stream-stdio requires redirected input.");
        var signal = new CancelSignal();
        new Thread(() => {
            try
            {
                var input = Console.ReadLine();
                signal.Requested = input == "cancel" || input == null;
            }
            catch (IOException) { signal.Requested = true; }
        }) { IsBackground = true }.Start();
        return () => signal.Requested;
    }

    private static void WithScanner(Geometry requested, string target, bool banded = false,
        Func<bool> canceled = null, bool capabilities = false)
    {
        using (var gate = new Mutex(false, @"Local\V550ProjectCapture"))
        {
            bool acquired;
            try { acquired = gate.WaitOne(0); }
            catch (AbandonedMutexException) { acquired = true; }
            if (!acquired)
                throw new InvalidOperationException("A project scan is already in progress.");
            try { ConnectAndRun(requested, target, banded, canceled, capabilities); }
            finally { gate.ReleaseMutex(); }
        }
    }

    private static void ConnectAndRun(Geometry requested, string target, bool banded, Func<bool> canceled,
        bool capabilities)
    {
        var clock = Stopwatch.StartNew();
        dynamic manager = Activator.CreateInstance(Type.GetTypeFromProgID("WIA.DeviceManager", true));
        dynamic device = null;
        dynamic item = null;
        try
        {
            dynamic match = null;
            foreach (dynamic info in manager.DeviceInfos)
            {
                if ((int)info.Type == 1 &&
                    String.Equals((string)info.Properties.Item("Name").Value, "EPSON Perfection V550",
                                  StringComparison.OrdinalIgnoreCase))
                {
                    if (match != null)
                        throw new InvalidOperationException("More than one Epson Perfection V550 was found.");
                    match = info;
                }
            }
            if (match == null)
                throw new InvalidOperationException("Epson Perfection V550 was not found in Windows WIA.");

            if (banded)
            {
                BandedWia.Capture((string)match.DeviceID, requested, target, clock, WriteJson, canceled);
                return;
            }
            device = match.Connect();
            long connectMs = clock.ElapsedMilliseconds;
            if ((Read(device, DocumentHandlingCapabilities) & Flatbed) == 0)
                throw new InvalidOperationException("Expected the V550 flatbed.");
            if (capabilities)
            {
                ReportCapabilities(device);
                return;
            }
            if ((int)device.Items.Count != 1)
                throw new InvalidOperationException("Expected the V550 flatbed with one acquisition item.");
            item = device.Items.Item(1);
            var original = ReadGeometry(item);
            int bits = Read(item, BitsPerPixel);
            int dataType = Read(item, DataType);
            int brightness = Read(item, Brightness);
            int contrast = Read(item, Contrast);
            if (requested == null)
            {
                WriteJson(new {
                    device = "EPSON Perfection V550",
                    item = (string)Property(item, 4098).Value,
                    connect_ms = connectMs,
                    geometry = original, bits_per_pixel = bits, data_type = dataType,
                    brightness, contrast
                });
                return;
            }

            var result = Capture(item, original, requested, target);
            WriteJson(new {
                device = "EPSON Perfection V550",
                captured_at_utc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture),
                connect_ms = connectMs, geometry_before = original,
                bits_per_pixel = bits, data_type = dataType, brightness, contrast, capture = result
            });
        }
        finally
        {
            if (item != null) Marshal.FinalReleaseComObject(item);
            if (device != null) Marshal.FinalReleaseComObject(device);
            Marshal.FinalReleaseComObject(manager);
        }
    }

    private static object Capture(dynamic item, Geometry original, Geometry requested, string target)
    {
        var timer = Stopwatch.StartNew();
        dynamic image = null;
        var pending = Path.Combine(Path.GetDirectoryName(target), Guid.NewGuid().ToString("N") + ".bmp");
        try
        {
            Geometry actual;
            long configureMs;
            long transferMs;
            try
            {
                SetResolution(item, requested);
                var fullWidth = (int)Property(item, XExtent).SubTypeMax;
                var fullHeight = (int)Property(item, YExtent).SubTypeMax;
                if (requested.width == 0) requested.width = fullWidth;
                if (requested.height == 0) requested.height = fullHeight;
                if ((long)requested.x + requested.width > fullWidth ||
                    (long)requested.y + requested.height > fullHeight ||
                    (long)requested.width * requested.height > MaxPreviewPixels)
                    throw new ArgumentException("The requested area is outside the available preview dimensions.");
                SetArea(item, requested);
                actual = ReadGeometry(item);
                if (!actual.Matches(requested))
                    throw new InvalidOperationException("The driver did not apply the requested scan geometry.");
                configureMs = timer.ElapsedMilliseconds;
                timer.Restart();
                image = item.Transfer(Bmp);
                transferMs = timer.ElapsedMilliseconds;
            }
            finally
            {
                SetResolution(item, original);
                SetArea(item, original);
                if (!ReadGeometry(item).Matches(original))
                    throw new InvalidOperationException("WIA did not restore the original session geometry.");
            }

            int width = image.Width;
            int height = image.Height;
            if (!String.Equals((string)image.FormatID, Bmp, StringComparison.OrdinalIgnoreCase) ||
                width != actual.width || height != actual.height)
                throw new InvalidOperationException("The acquired image does not match the requested BMP dimensions.");

            timer.Restart();
            image.SaveFile(pending);
            File.Move(pending, target);
            var saveMs = timer.ElapsedMilliseconds;
            return new {
                geometry = actual, width, height, configure_ms = configureMs,
                transfer_ms = transferMs, save_ms = saveMs,
                file_bytes = new FileInfo(target).Length,
                geometry_restored = true
            };
        }
        finally
        {
            if (image != null) Marshal.FinalReleaseComObject(image);
            if (File.Exists(pending)) File.Delete(pending);
        }
    }

    private static void ReportCapabilities(dynamic device)
    {
        var items = new List<object>();
        foreach (dynamic item in device.Items)
        {
            try
            {
                var properties = new Dictionary<string, object>();
                foreach (dynamic property in item.Properties)
                {
                    try
                    {
                        int id = property.PropertyID;
                        if (id == DataType || id == BitsPerPixel ||
                            id == XResolution || id == YResolution || id == XExtent || id == YExtent)
                            properties.Add(id.ToString(CultureInfo.InvariantCulture), DescribeProperty(property));
                    }
                    finally { Marshal.ReleaseComObject(property); }
                }
                var formats = new List<string>();
                foreach (string format in item.Formats) formats.Add(format);
                items.Add(new { properties, formats });
            }
            finally { Marshal.ReleaseComObject(item); }
        }
        WriteJson(new { architecture_bits = IntPtr.Size * 8, medium = "flatbed", items });
    }

    private static object DescribeProperty(dynamic property)
    {
        int value = property.Value, kind = property.SubType;
        bool readOnly = property.IsReadOnly;
        if (kind == 1)
            return new { value, readOnly, min = (int)property.SubTypeMin,
                max = (int)property.SubTypeMax, step = (int)property.SubTypeStep };
        if (kind == 2 || kind == 3)
        {
            var values = new List<int>();
            foreach (int entry in property.SubTypeValues) values.Add(entry);
            return new { value, readOnly, kind, values };
        }
        return new { value, readOnly, kind };
    }

    private static void WriteJson(object value)
    {
        Console.WriteLine(new JavaScriptSerializer().Serialize(value));
    }

    private static int Read(dynamic item, int id)
    {
        return (int)Property(item, id).Value;
    }

    private static void Set(dynamic item, int id, int value)
    {
        dynamic property = Property(item, id);
        if ((int)property.Value != value)
            property.Value = value;
    }

    private static dynamic Property(dynamic item, int id)
    {
        foreach (dynamic property in item.Properties)
            if ((int)property.PropertyID == id)
                return property;
        throw new InvalidOperationException("Missing WIA property " + id + ".");
    }

    private static Geometry ReadGeometry(dynamic item)
    {
        return new Geometry {
            dpi_x = Read(item, XResolution), dpi_y = Read(item, YResolution),
            x = Read(item, XPosition), y = Read(item, YPosition),
            width = Read(item, XExtent), height = Read(item, YExtent)
        };
    }

    private static void SetResolution(dynamic item, Geometry value)
    {
        Set(item, XPosition, 0);
        Set(item, YPosition, 0);
        Set(item, XResolution, value.dpi_x);
        Set(item, YResolution, value.dpi_y);
    }

    private static void SetArea(dynamic item, Geometry value)
    {
        Set(item, XExtent, value.width);
        Set(item, YExtent, value.height);
        Set(item, XPosition, value.x);
        Set(item, YPosition, value.y);
    }
}
