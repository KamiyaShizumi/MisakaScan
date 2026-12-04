using System;
using System.ComponentModel;
using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;

// Receives top-down Epson rows and writes one PNG with bounded memory use.
internal sealed class PngScanWriter : IDisposable
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool MoveFileEx(string source, string target, int flags);

    private const int AdlerModulus = 65521;
    private const int BufferSize = 65536;
    private readonly string target, temporary;
    private readonly int width, height, depth, components, rowBytes, rowStride, pixelBytes;
    private readonly byte[] pending;
    private FileStream file;
    private IdatStream idat;
    private DeflateStream deflate;
    private int rows, used;
    private uint adlerA = 1, adlerB;
    private bool published;

    public PngScanWriter(string path, int width, int height, int depth, int components,
        double dpiX, double dpiY, byte[] profile)
    {
        if (width <= 0 || height <= 0 ||
            !(components == 1 && (depth == 1 || depth == 8 || depth == 16) ||
              components == 3 && (depth == 8 || depth == 16)))
            throw new ArgumentException("Unsupported PNG dimensions or pixel format.");
        this.width = width;
        this.height = height;
        this.depth = depth;
        this.components = components;
        rowBytes = checked((width * depth * components + 7) / 8);
        rowStride = checked(rowBytes + 1);
        pixelBytes = Math.Max(1, depth * components / 8);
        pending = new byte[Math.Max(1, BufferSize / rowStride) * rowStride];
        target = Path.GetFullPath(path);
        temporary = Path.Combine(Path.GetDirectoryName(target), ".misaka-" + Guid.NewGuid().ToString("N") + ".tmp");
        file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        try
        {
            byte[] signature = {137, 80, 78, 71, 13, 10, 26, 10};
            file.Write(signature, 0, signature.Length);
            var header = new byte[13];
            StoreBigEndian(header, 0, (uint)width);
            StoreBigEndian(header, 4, (uint)height);
            header[8] = (byte)depth;
            header[9] = (byte)(components == 3 ? 2 : 0);
            Chunk(file, "IHDR", header, header.Length);
            WriteResolution(dpiX, dpiY);
            WriteProfile(profile);
            idat = new IdatStream(file);
            WriteZlibHeader(idat);
            deflate = new DeflateStream(idat, CompressionLevel.Optimal, true);
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    internal int RowBytes { get { return rowBytes; } }
    internal int Rows { get { return rows; } }

    public void WriteRow(IntPtr pixels, bool invertBilevel)
    {
        if (pixels == IntPtr.Zero || rows >= height)
            throw new InvalidDataException("The scan returned more rows than the PNG header declares.");
        int end = used + rowBytes;
        Marshal.Copy(pixels, pending, used + 1, rowBytes);
        if (depth == 1)
        {
            if (invertBilevel)
                for (int i = used + 1; i <= end; i++) pending[i] = (byte)~pending[i];
            int remainder = width & 7;
            if (remainder != 0) pending[end] &= (byte)(0xff << (8 - remainder));
        }
        // Sub filtering retains every sample and compresses flat areas and gradients.
        pending[used] = 1;
        int first = used + 1;
        if (depth == 16)
        {
            // Read the preceding pixel in scanner byte order before overwriting it.
            for (int i = end - 1; i >= first + pixelBytes; i -= 2)
            {
                byte low = pending[i];
                pending[i] = unchecked((byte)(pending[i + 1] - pending[i - pixelBytes + 1]));
                pending[i + 1] = unchecked((byte)(low - pending[i - pixelBytes]));
            }
            for (int i = first; i < first + pixelBytes; i += 2)
            {
                byte low = pending[i];
                pending[i] = pending[i + 1];
                pending[i + 1] = low;
            }
        }
        else
        {
            for (int i = end; i >= first + pixelBytes; i--)
                pending[i] = unchecked((byte)(pending[i] - pending[i - pixelBytes]));
        }
        used += rowStride;
        rows++;
        if (used == pending.Length) WritePending();
    }

    private void WritePending()
    {
        if (used == 0) return;
        UpdateAdler(pending, used, ref adlerA, ref adlerB);
        deflate.Write(pending, 0, used);
        used = 0;
    }

    public void Complete()
    {
        if (rows != height) throw new InvalidDataException("The scan ended before all PNG rows arrived.");
        WritePending();
        deflate.Dispose();
        deflate = null;
        WriteBigEndian(idat, (adlerB << 16) | adlerA);
        idat.Flush();
        Chunk(file, "IEND", new byte[0], 0);
        file.Flush(true);
        file.Dispose();
        file = null;
        // The host has already applied its overwrite and numbering settings.
        if (!MoveFileEx(temporary, target, 1))
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not publish the PNG scan.");
        published = true;
    }

    public void Dispose()
    {
        try
        {
            if (deflate != null) deflate.Dispose();
        }
        finally
        {
            try { if (file != null) file.Dispose(); }
            finally { if (!published) File.Delete(temporary); }
        }
    }

    private void WriteResolution(double x, double y)
    {
        if (!(x > 0 && y > 0 && x < 1000000 && y < 1000000)) return;
        var payload = new byte[9];
        StoreBigEndian(payload, 0, (uint)Math.Round(x / 0.0254));
        StoreBigEndian(payload, 4, (uint)Math.Round(y / 0.0254));
        payload[8] = 1;
        Chunk(file, "pHYs", payload, payload.Length);
    }

    private void WriteProfile(byte[] profile)
    {
        if (profile == null || profile.Length < 128 ||
            Encoding.ASCII.GetString(profile, 36, 4) != "acsp" ||
            Encoding.ASCII.GetString(profile, 16, 4) != (components == 3 ? "RGB " : "GRAY")) return;
        using (var payload = new MemoryStream())
        {
            byte[] name = {73, 67, 67, 0, 0};
            payload.Write(name, 0, name.Length);
            WriteZlibHeader(payload);
            using (var compressed = new DeflateStream(payload, CompressionLevel.Optimal, true))
                compressed.Write(profile, 0, profile.Length);
            uint a = 1, b = 0;
            UpdateAdler(profile, profile.Length, ref a, ref b);
            WriteBigEndian(payload, (b << 16) | a);
            Chunk(file, "iCCP", payload.GetBuffer(), (int)payload.Length);
        }
    }

    // Framework DeflateStream emits raw DEFLATE. PNG requires an RFC 1950 wrapper.
    private static void WriteZlibHeader(Stream stream)
    {
        stream.WriteByte(0x78);
        stream.WriteByte(0x9c);
    }

    private static void UpdateAdler(byte[] data, int length, ref uint a, ref uint b)
    {
        int index = 0;
        while (index < length)
        {
            int end = Math.Min(index + 5552, length);
            for (; index < end; index++)
            {
                a += data[index];
                b += a;
            }
            a %= AdlerModulus;
            b %= AdlerModulus;
        }
    }

    private static readonly uint[] CrcTable = MakeCrcTable();

    private static uint[] MakeCrcTable()
    {
        var table = new uint[256];
        for (uint i = 0; i < table.Length; i++)
        {
            uint crc = i;
            for (int bit = 0; bit < 8; bit++)
                crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0u : 0xedb88320u);
            table[i] = crc;
        }
        return table;
    }

    private static void Chunk(Stream output, string type, byte[] data, int count)
    {
        byte[] kind = Encoding.ASCII.GetBytes(type);
        WriteBigEndian(output, (uint)count);
        output.Write(kind, 0, kind.Length);
        output.Write(data, 0, count);
        uint crc = 0xffffffffu;
        foreach (byte value in kind) crc = CrcTable[(crc ^ value) & 255] ^ (crc >> 8);
        for (int i = 0; i < count; i++) crc = CrcTable[(crc ^ data[i]) & 255] ^ (crc >> 8);
        WriteBigEndian(output, ~crc);
    }

    private static void StoreBigEndian(byte[] buffer, int offset, uint value)
    {
        buffer[offset] = (byte)(value >> 24);
        buffer[offset + 1] = (byte)(value >> 16);
        buffer[offset + 2] = (byte)(value >> 8);
        buffer[offset + 3] = (byte)value;
    }

    private static void WriteBigEndian(Stream stream, uint value)
    {
        var bytes = new byte[4];
        StoreBigEndian(bytes, 0, value);
        stream.Write(bytes, 0, bytes.Length);
    }

    private sealed class IdatStream : Stream
    {
        private readonly Stream file;
        private readonly byte[] buffer = new byte[BufferSize];
        private int used;

        internal IdatStream(Stream file) { this.file = file; }

        public override bool CanRead { get { return false; } }
        public override bool CanSeek { get { return false; } }
        public override bool CanWrite { get { return true; } }
        public override long Length { get { throw new NotSupportedException(); } }
        public override long Position
        {
            get { throw new NotSupportedException(); }
            set { throw new NotSupportedException(); }
        }
        public override int Read(byte[] data, int offset, int count) { throw new NotSupportedException(); }
        public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
        public override void SetLength(long length) { throw new NotSupportedException(); }

        public override void Write(byte[] data, int offset, int count)
        {
            while (count != 0)
            {
                int size = Math.Min(buffer.Length - used, count);
                Buffer.BlockCopy(data, offset, buffer, used, size);
                used += size;
                offset += size;
                count -= size;
                if (used == buffer.Length) Flush();
            }
        }

        public override void Flush()
        {
            if (used == 0) return;
            Chunk(file, "IDAT", buffer, used);
            used = 0;
        }
    }
}
