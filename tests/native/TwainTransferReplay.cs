// Copyright (c) 2026 KamiyaShizumi
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;

internal static class TwainTransferReplay
{
    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            if (args.Length == 1 && args[0] == "--benchmark")
                TwainV550.BenchmarkRows();
            else
                TwainV550.TestRows(args.Length == 1 && args[0] == "--baseline");
            return 0;
        }
        catch (Exception error) { Console.Error.WriteLine(error); return 1; }
    }
}

internal sealed partial class TwainV550
{
    [StructLayout(LayoutKind.Sequential)]
    private struct ReplayIo
    {
        public ulong Reads, Writes, Other, ReadBytes, WrittenBytes, OtherBytes;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetProcessIoCounters(IntPtr process, out ReplayIo counters);

    private sealed class StripSource
    {
        private readonly int width, height, bandRows, rowBytes, failBand;
        private readonly byte[] pixels;
        private readonly bool cancel;
        private int row, band;
        internal readonly List<ushort> Cleanup = new List<ushort>();

        internal StripSource(TwainV550 scanner, int width, int height, int bandRows,
            int padding, int failBand = -1, bool cancel = false)
        {
            this.width = width;
            this.height = height;
            this.bandRows = bandRows;
            this.failBand = failBand;
            this.cancel = cancel;
            rowBytes = width * 3 + padding;
            Capacity = rowBytes * bandRows;
            pixels = new byte[Capacity];
            for (int i = 0; i < pixels.Length; i++) pixels[i] = (byte)(i * 31 + 7);
            scanner.dsm = Transfer;
        }

        internal int Capacity { get; private set; }

        private ushort Transfer(IntPtr app, IntPtr source, uint group, ushort action, ushort message, IntPtr data)
        {
            if (group == 2 && action == MemoryTransfer && message == Get)
            {
                if (band++ == failBand) return cancel ? Cancel : Failure;
                int rows = Math.Min(bandRows, height - row);
                Marshal.Copy(pixels, 0, Marshal.ReadIntPtr(data, 34), rows * rowBytes);
                Marshal.WriteInt32(data, 2, rowBytes);
                Marshal.WriteInt32(data, 6, width);
                Marshal.WriteInt32(data, 10, rows);
                Marshal.WriteInt32(data, 18, row);
                Marshal.WriteInt32(data, 22, rows * rowBytes);
                row += rows;
                return row == height ? TransferDone : Success;
            }
            if (group == 1 && action == Status && message == Get)
                Marshal.WriteInt16(data, 5); // TWCC_OPERATIONERROR after a simulated disconnect.
            else if (group == 1 && action == Pending)
            {
                Cleanup.Add(message);
                Marshal.WriteInt16(data, message == 0x701 && failBand >= 0 ? (short)1 : (short)0);
            }
            else
                throw new InvalidOperationException("Unexpected simulated TWAIN operation.");
            return Success;
        }
    }

    private static void CheckReplay(bool ok, string reason)
    {
        if (!ok) throw new InvalidDataException(reason);
    }

    internal static void TestRows(bool baseline)
    {
        foreach (int padding in new[] {0, 2})
        {
            using (var scanner = new TwainV550())
            using (var stream = new MemoryStream())
            {
                var source = new StripSource(scanner, 5, 7, 3, padding);
                bool state = false;
                ReplayRows(scanner, source, 5, 7, stream, ref state);
                byte[] rows = stream.ToArray();
                CheckReplay(state && rows.Length == 105, "Unexpected complete scan geometry.");
                for (int i = 0; i < rows.Length; i++)
                {
                    int origin = (i / 15 % 3) * (15 + padding) + i % 15;
                    CheckReplay(rows[i] == (byte)(origin * 31 + 7), "Output pixel bytes changed.");
                }
            }
        }

        CheckRecovery(0, false, baseline ? "1793,7" : "7");
        CheckRecovery(1, false, "1793,7");
        CheckRecovery(0, true, "1793,7");
        if (!baseline)
        {
            using (var scanner = new TwainV550())
            {
                scanner.dsm = (app, source, group, action, message, data) => 5; // TWRC_NOTDSEVENT.
                var timer = Stopwatch.StartNew();
                var method = typeof(TwainV550).GetMethod("WaitForImage", BindingFlags.NonPublic | BindingFlags.Instance);
                try { method.Invoke(scanner, new object[] { TimeSpan.FromMilliseconds(35) }); }
                catch (TargetInvocationException error)
                {
                    CheckReplay(error.InnerException is TimeoutException && timer.ElapsedMilliseconds < 1000,
                        "Image-ready timeout did not terminate promptly.");
                    Console.WriteLine("Image-ready timeout returned in {0} ms.", timer.ElapsedMilliseconds);
                    return;
                }
                throw new InvalidOperationException("A missing ready message did not time out.");
            }
        }
    }

    private static void CheckRecovery(int failingBand, bool cancel, string order)
    {
        using (var scanner = new TwainV550())
        using (var stream = new MemoryStream())
        {
            var source = new StripSource(scanner, 5, 7, 3, 0, failingBand, cancel);
            bool inTransfer = false, pending = true;
            Exception failure = null;
            try { ReplayRows(scanner, source, 5, 7, stream, ref inTransfer); }
            catch (Exception error) { failure = error; }
            CheckReplay(cancel ? failure is OperationCanceledException :
                failure is IOException && failure.Message.Contains("TWCC=5"), "Unexpected scan failure.");
            CheckReplay(stream.Length == failingBand * 45, "A failed strip leaked output bytes.");
            IntPtr data = Marshal.AllocHGlobal(8);
            try { scanner.FinishTransfer(data, ref pending, ref inTransfer); }
            finally { Marshal.FreeHGlobal(data); }
            string cleanup = String.Join(",", source.Cleanup);
            CheckReplay(!pending && !inTransfer && cleanup == order, "Wrong recovery sequence: " + cleanup);
            Console.WriteLine("Failure at strip {0}, cancel {1}: {2}", failingBand, cancel, cleanup);

            var retry = new StripSource(scanner, 5, 7, 3, 0);
            stream.SetLength(0);
            ReplayRows(scanner, retry, 5, 7, stream, ref inTransfer);
            CheckReplay(stream.Length == 105, "Recovery did not allow a fresh image.");
        }
    }

    private static void ReplayRows(TwainV550 scanner, StripSource source, int width, int height,
        Stream stream, ref bool state)
    {
        IntPtr info = Marshal.AllocHGlobal(64);
        try
        {
            using (var writer = new BinaryWriter(stream, Encoding.UTF8, true))
            {
                scanner.ReceiveRows(info, source.Capacity, width, height, 24, writer, ref state);
            }
        }
        finally { Marshal.FreeHGlobal(info); }
    }

    internal static void BenchmarkRows()
    {
        const int Width = 2048, Height = 8192, RowsPerBand = 16;
        using (var scanner = new TwainV550())
        using (var process = Process.GetCurrentProcess())
        {
            bool state = false;
            ReplayRows(scanner, new StripSource(scanner, 8, 2, 2, 0), 8, 2, Stream.Null, ref state);
            var source = new StripSource(scanner, Width, Height, RowsPerBand, 0);
            using (Stream output = Console.OpenStandardOutput())
            {
                ReplayIo before, after;
                var cpu = process.TotalProcessorTime;
                CheckReplay(GetProcessIoCounters(process.Handle, out before), "No I/O counters.");
                var timer = Stopwatch.StartNew();
                ReplayRows(scanner, source, Width, Height, output, ref state);
                timer.Stop();
                CheckReplay(GetProcessIoCounters(process.Handle, out after), "No I/O counters.");
                process.Refresh();
                Console.Error.WriteLine("{0:F3},{1:F3},{2},{3},{4},{5}", timer.Elapsed.TotalMilliseconds,
                    (process.TotalProcessorTime - cpu).TotalMilliseconds, process.PeakWorkingSet64,
                    process.PrivateMemorySize64, after.Writes - before.Writes, after.WrittenBytes - before.WrittenBytes);
            }
        }
    }
}
