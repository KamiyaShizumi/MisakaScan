using System;
using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;

internal static class ExportScanPng
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length != 2)
        {
            Console.Error.WriteLine("Usage: ExportScanPng.exe input.tif output.png");
            return 2;
        }

        try
        {
            var location = new DirectoryInfo(AppDomain.CurrentDomain.BaseDirectory);
            if (location.Name != "output" || location.Parent.Name != ".agent-work")
                throw new IOException("Run this program from the project's .agent-work\\output directory.");
            var project = location.Parent.Parent.FullName;
            var source = ProjectPath(project, args[0]);
            var target = ProjectPath(project, args[1]);
            var extension = Path.GetExtension(source).ToLowerInvariant();
            if ((extension != ".tif" && extension != ".tiff") ||
                !String.Equals(Path.GetExtension(target), ".png", StringComparison.OrdinalIgnoreCase))
                throw new ArgumentException("Provide a TIFF input and a PNG output.");
            if (File.Exists(target))
                throw new IOException("Output already exists: " + target);
            Export(source, target);
            Console.WriteLine(target);
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error.Message);
            return 1;
        }
    }

    private static string ProjectPath(string project, string path)
    {
        var full = Path.GetFullPath(path);
        if (!full.StartsWith(project + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("Path must be inside the V550 project: " + full);
        if (full.IndexOf(':', 2) >= 0)
            throw new ArgumentException("Alternate data streams are unsupported: " + full);
        for (var part = full; !String.Equals(part, project, StringComparison.OrdinalIgnoreCase);
             part = Path.GetDirectoryName(part))
        {
            if ((Directory.Exists(part) || File.Exists(part)) &&
                (File.GetAttributes(part) & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Linked paths are unsupported: " + part);
        }
        return full;
    }

    private static void Export(string source, string target)
    {
        using (var input = File.OpenRead(source))
        {
            var decoder = new TiffBitmapDecoder(input,
                BitmapCreateOptions.PreservePixelFormat | BitmapCreateOptions.IgnoreColorProfile,
                BitmapCacheOption.OnDemand);
            if (decoder.Frames.Count != 1)
                throw new ArgumentException("Provide a single-page TIFF.");
            var frame = decoder.Frames[0];
            if (frame.Format != PixelFormats.Bgr24 && frame.Format != PixelFormats.Rgb24 &&
                frame.Format != PixelFormats.Rgb48 && frame.Format != PixelFormats.Gray8 &&
                frame.Format != PixelFormats.Gray16)
                throw new ArgumentException("Unsupported TIFF pixel format: " + frame.Format);
            var metadata = frame.Metadata as BitmapMetadata;
            var orientation = metadata == null ? null : metadata.GetQuery("/ifd/{ushort=274}");
            if (orientation != null && Convert.ToInt32(orientation) != 1)
                throw new ArgumentException("Normalize TIFF orientation before exporting.");

            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(frame, null, null, frame.ColorContexts));
            var staging = Path.Combine(Path.GetDirectoryName(target), Path.GetRandomFileName());
            var staged = new FileStream(staging, FileMode.CreateNew, FileAccess.Write);
            try
            {
                using (staged) { encoder.Save(staged); }
                File.Move(staging, target);
            }
            finally
            {
                if (File.Exists(staging))
                    File.Delete(staging);
            }
        }
    }
}
