using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

// Starts the bundled scan tools without using or modifying a system Python installation.
internal static class MisakaScanLauncher
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindow(string className, string title);
    [DllImport("user32.dll")]
    private static extern bool ShowWindowAsync(IntPtr window, int command);
    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr window);
    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length != 1 || (args[0] != "extra" && args[0] != "single" && args[0] != "preview"))
            return 2;
        try
        {
            bool ownsPreview;
            using (var lockPreview = new Mutex(true, @"Local\MISAKA.Scan.UnifiedPreview", out ownsPreview))
            {
                if (!ownsPreview)
                {
                    var existing = FindWindow("TkTopLevel", "MISAKA Scan - 预览");
                    if (existing != IntPtr.Zero)
                    {
                        ShowWindowAsync(existing, 9);
                        SetForegroundWindow(existing);
                    }
                    return 0;
                }
                try { return RunPreview(args[0]); }
                finally { lockPreview.ReleaseMutex(); }
            }
        }
        catch (Exception error)
        {
            MessageBox.Show(error.Message, "MISAKA Scan", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    private static int RunPreview(string mode)
    {
        var folder = AppDomain.CurrentDomain.BaseDirectory;
        var python = Path.Combine(folder, "runtime", "pythonw.exe");
        var script = Path.Combine(folder, "preview-review.py");
        var output = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Misaka Scan", "Scans");
        Directory.CreateDirectory(output);
        var arguments = "-I -B \"" + Path.Combine(folder, "start-scan.py") + "\" \"" + script + "\" " + mode;
        var start = new ProcessStartInfo(python, arguments) { WorkingDirectory = folder, UseShellExecute = false };
        using (var process = Process.Start(start))
        {
            if (process == null) throw new IOException("无法打开预览窗口。");
            process.WaitForExit();
            return process.ExitCode;
        }
    }
}
