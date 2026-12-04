using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

internal sealed partial class TwainV550
{
    private const ushort Set = 6, Reset = 7, Layout = 0x102, ImageInfo = 0x101, MemoryTransfer = 0x103;
    private const ushort SetupMemory = 6, UserInterface = 9, Pending = 5, Event = 2;
    private const ushort TransferDone = 6, Cancel = 3;
    private volatile bool cancelRequested;

    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern bool PeekMessageW(IntPtr message, IntPtr window, uint first, uint last, uint remove);
    [DllImport("user32.dll")]
    private static extern bool TranslateMessage(IntPtr message);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr DispatchMessageW(IntPtr message);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GlobalAlloc(uint flags, UIntPtr size);

    private void SetScalar(ushort id, ushort kind, int value)
    {
        IntPtr handle = GlobalAlloc(0x42, new UIntPtr(6));
        if (handle == IntPtr.Zero) throw new OutOfMemoryException();
        IntPtr cap = Marshal.AllocHGlobal(8);
        try
        {
            IntPtr data = GlobalLock(handle);
            if (data == IntPtr.Zero) throw new InvalidOperationException("TWAIN setting allocation failed.");
            try
            {
                Marshal.WriteInt16(data, (short)kind);
                Marshal.WriteInt32(data, 2, value);
            }
            finally { GlobalUnlock(handle); }
            Marshal.WriteInt16(cap, unchecked((short)id));
            Marshal.WriteInt16(cap, 2, 5);
            Marshal.WriteIntPtr(cap, 4, handle);
            ushort rc = Call(Capability, Set, cap);
            if (rc != Success && rc != 2)
                throw new InvalidOperationException("Set TWAIN capability 0x" + id.ToString("x4") +
                    ": TWRC=" + rc + " TWCC=" + Condition());
        }
        finally
        {
            Marshal.FreeHGlobal(cap);
            GlobalFree(handle);
        }
    }

    private static void WriteFixed(IntPtr data, int offset, double value)
    {
        int fixedValue = (int)Math.Round(value * 65536);
        Marshal.WriteInt16(data, offset, (short)(fixedValue >> 16));
        Marshal.WriteInt16(data, offset + 2, unchecked((short)fixedValue));
    }

    private void Configure(int dpi, int depth, double[] area, IntPtr layout)
    {
        // TWAIN's numeric units are inches and this worker only handles packed RGB.
        SetScalar(0x0102, 4, 0);
        SetScalar(0x0101, 4, 2);
        if (depth == 48)
        {
            try { SetScalar(0x112b, 4, 48); }
            catch (InvalidOperationException) { SetScalar(0x112b, 4, 16); }
        }
        SetScalar(0x0103, 4, 2);
        SetScalar(0x0001, 1, 1);
        Require(Layout, Get, layout, "Read default scan area", 2);
        WriteArea(layout, area);
        SetLayout(layout, "Set scan area");
        SetScalar(0x1118, 7, dpi);
        SetScalar(0x1119, 7, dpi);
        WriteArea(layout, area);
        SetLayout(layout, "Apply scan area at requested DPI");
    }

    private void SetLayout(IntPtr layout, string operation)
    {
        ushort rc = Call(Layout, Set, layout, 2);
        if (rc != Success && rc != 2)
            throw new InvalidOperationException(operation + ": TWRC=" + rc + " TWCC=" + Condition());
    }

    private static void WriteArea(IntPtr layout, double[] area)
    {
        WriteFixed(layout, 0, area[0]);
        WriteFixed(layout, 4, area[1]);
        WriteFixed(layout, 8, area[0] + area[2]);
        WriteFixed(layout, 12, area[1] + area[3]);
    }

    private void Capture(int dpi, int depth, double[] area)
    {
        if (dpi < 50 || dpi > 6400 || (depth != 24 && depth != 48) || area[0] < 0 || area[1] < 0 ||
            !(area[2] > 0 && area[3] > 0 && area[0] + area[2] <= 8.5 && area[1] + area[3] <= 11.7))
            throw new ArgumentException("Scan parameters must fit the V550 flatbed.");
        if (!Console.IsOutputRedirected || !Console.IsInputRedirected)
            throw new ArgumentException("Capture needs redirected binary output and cancellation input.");
        new Thread(() => {
            try { Console.ReadLine(); }
            catch (IOException) { }
            cancelRequested = true;
        }) { IsBackground = true }.Start();

        var data = Marshal.AllocHGlobal(64);
        var ui = Marshal.AllocHGlobal(8);
        var originalLayout = Marshal.AllocHGlobal(28);
        var layout = Marshal.AllocHGlobal(28);
        bool enabled = false, pending = false, inTransfer = false, configured = false;
        try
        {
            Require(Layout, Get, originalLayout, "Read original scan area", 2);
            configured = true;
            Configure(dpi, depth, area, layout);
            Marshal.WriteInt32(ui, 0);
            Marshal.WriteIntPtr(ui, 4, parent.Handle);
            Require(UserInterface, 0x502, ui, "Start one headless TWAIN scan");
            enabled = true;
            WaitForImage(TimeSpan.FromSeconds(90));
            pending = true;
            Require(ImageInfo, Get, data, "Read captured image geometry", 2);
            int width = Marshal.ReadInt32(data, 8), height = Marshal.ReadInt32(data, 12);
            int actualDepth = Marshal.ReadInt16(data, 34);
            double xDpi = Number(data, 0, 7), yDpi = Number(data, 4, 7);
            if (width <= 0 || height <= 0 || Math.Abs(width - area[2] * dpi) > 8 ||
                Math.Abs(height - area[3] * dpi) > 8 || Marshal.ReadInt16(data, 16) != 3 ||
                actualDepth != depth || Marshal.ReadInt16(data, 36) != 0 || Marshal.ReadInt16(data, 38) != 2 ||
                Marshal.ReadInt16(data, 40) != 0 || xDpi != dpi || yDpi != dpi)
                throw new InvalidDataException("Driver returned " + width + "×" + height + " at " + xDpi + "×" +
                    yDpi + " DPI, " + actualDepth + " bits; requested packed RGB " + dpi + " DPI, " + depth + " bits.");
            Require(SetupMemory, Get, data, "Read TWAIN buffer sizes");
            int bufferSize = Marshal.ReadInt32(data, 8);
            if (bufferSize < Marshal.ReadInt32(data, 0) || bufferSize > 16 * 1024 * 1024 ||
                bufferSize < checked(width * depth / 8))
                throw new InvalidDataException("Unsupported TWAIN memory transfer size: " + bufferSize);
            using (var writer = new BinaryWriter(Console.OpenStandardOutput()))
            {
                writer.Write(new byte[] { 0x4d, 0x53, 0x52, 0x31 }); // MSR1, followed by packed RGB rows.
                writer.Write(width);
                writer.Write(height);
                writer.Write(dpi);
                writer.Write(depth);
                writer.Flush();
                ReceiveRows(data, bufferSize, width, height, depth, writer, ref inTransfer);
                FinishTransfer(data, ref pending, ref inTransfer, true);
            }
        }
        finally
        {
            try
            {
                if (enabled)
                {
                    try { FinishTransfer(data, ref pending, ref inTransfer); }
                    finally { Require(UserInterface, 0x501, ui, "Disable TWAIN source"); }
                }
            }
            finally
            {
                try
                {
                    if (configured)
                    {
                        // Opening the source creates session-local capabilities. Restore the original layout.
                        SetLayout(originalLayout, "Restore original TWAIN layout");
                    }
                }
                finally
                {
                    Marshal.FreeHGlobal(layout);
                    Marshal.FreeHGlobal(originalLayout);
                    Marshal.FreeHGlobal(ui);
                    Marshal.FreeHGlobal(data);
                }
            }
        }
    }

    private void WaitForImage(TimeSpan timeout)
    {
        var msg = Marshal.AllocHGlobal(32);
        var ev = Marshal.AllocHGlobal(6);
        var timer = Stopwatch.StartNew();
        try
        {
            Marshal.WriteIntPtr(ev, msg);
            while (timer.Elapsed < timeout)
            {
                if (cancelRequested) throw new OperationCanceledException();
                if (!PeekMessageW(msg, IntPtr.Zero, 0, 0, 1))
                {
                    Thread.Sleep(10);
                    continue;
                }
                Marshal.WriteInt16(ev, 4, 0);
                ushort rc = Call(Event, 0x601, ev);
                if (rc == 4)
                {
                    ushort received = (ushort)Marshal.ReadInt16(ev, 4);
                    if (received == 0x101) return;
                    if (received == 0x102 || received == 0x103) throw new OperationCanceledException();
                }
                else
                {
                    TranslateMessage(msg);
                    DispatchMessageW(msg);
                }
            }
            throw new TimeoutException("Epson TWAIN did not report a ready image.");
        }
        finally
        {
            Marshal.FreeHGlobal(ev);
            Marshal.FreeHGlobal(msg);
        }
    }

    private void ReceiveRows(IntPtr data, int capacity, int width, int height, int depth,
        BinaryWriter writer, ref bool inTransfer)
    {
        var buffer = Marshal.AllocHGlobal(capacity);
        try
        {
            int stride = checked(width * depth / 8), nextRow = 0;
            byte[] chunk = new byte[capacity], empty = new byte[38];
            while (true)
            {
                if (cancelRequested) throw new OperationCanceledException();
                Marshal.Copy(empty, 0, data, empty.Length);
                Marshal.WriteInt32(data, 26, 9); // Application owns a pointer to the buffer.
                Marshal.WriteInt32(data, 30, capacity);
                Marshal.WriteIntPtr(data, 34, buffer);
                ushort rc = Call(MemoryTransfer, Get, data, 2);
                if (rc == Cancel)
                {
                    inTransfer = true;
                    throw new OperationCanceledException();
                }
                if (rc != Success && rc != TransferDone)
                    throw new IOException("Read TWAIN lines: TWRC=" + rc + " TWCC=" + Condition());
                // A failed first transfer leaves the source in state 6.
                inTransfer = true;
                int rowBytes = Marshal.ReadInt32(data, 2), columns = Marshal.ReadInt32(data, 6);
                int rows = Marshal.ReadInt32(data, 10), rowOffset = Marshal.ReadInt32(data, 18);
                int bytes = Marshal.ReadInt32(data, 22);
                if (rows == 0 && bytes == 0 && rc == TransferDone && nextRow == height) return;
                if (Marshal.ReadInt16(data) != 0 || Marshal.ReadInt32(data, 14) != 0 || columns != width ||
                    rowOffset != nextRow || rows <= 0 || rows > height - nextRow ||
                    rowBytes < stride || bytes > capacity || (long)rows * rowBytes != bytes)
                    throw new InvalidDataException("Unexpected TWAIN strip geometry: row " + rowOffset +
                        ", rows " + rows + ", columns " + columns + ", row bytes " + rowBytes + ", bytes " + bytes);
                Marshal.Copy(buffer, chunk, 0, bytes);
                if (rowBytes == stride)
                    writer.Write(chunk, 0, bytes);
                else
                    for (int row = 0; row < rows; row++)
                        writer.Write(chunk, row * rowBytes, stride);
                nextRow += rows;
                if (rc != TransferDone) continue;
                if (nextRow != height) throw new EndOfStreamException("TWAIN image ended before its final row.");
                return;
            }
        }
        finally { Marshal.FreeHGlobal(buffer); }
    }

    private void FinishTransfer(IntPtr data, ref bool pending, ref bool inTransfer, bool completed = false)
    {
        ushort result = Success;
        if (inTransfer)
        {
            inTransfer = false;
            result = Call(Pending, 0x701, data);
            pending = result != Success || Marshal.ReadInt16(data) != 0;
        }
        if (pending)
        {
            pending = false;
            Require(Pending, Reset, data, "Reset pending TWAIN transfer");
        }
        if (completed && result != Success) throw new IOException("TWAIN did not acknowledge the last transfer.");
    }
}
