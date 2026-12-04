using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Reflection;
using System.Security.Principal;
using System.Threading;
using System.Windows.Forms;

internal static class MisakaSetup
{
    private const string SetupTitle = "MISAKA Scan Setup";
    private static readonly string AppPath = Path.Combine(Environment.GetFolderPath(
        Environment.SpecialFolder.Windows), @"twain_32\escndv");

    [STAThread]
    private static int Main(string[] args)
    {
        AppContext.SetSwitch("Switch.System.IO.UseLegacyPathHandling", false);
        AppContext.SetSwitch("Switch.System.IO.BlockLongPaths", false);
        try
        {
            if (args.Length == 2 && args[0] == "--extract")
            {
                if (Directory.Exists(args[1]) || File.Exists(args[1])) throw new IOException("Choose a new extraction directory.");
                Extract(Path.GetFullPath(args[1]));
                return 0;
            }
            if (args.Length != 0) return 2;
            if (!new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator))
            {
                using (var elevated = Process.Start(new ProcessStartInfo(Application.ExecutablePath) {
                    Verb = "runas", UseShellExecute = true
                }))
                {
                    elevated.WaitForExit();
                    return elevated.ExitCode;
                }
            }
            using (var gate = new Mutex(false, @"Global\MisakaScanSetup"))
            {
                try {
                    if (!gate.WaitOne(0)) throw new IOException("Another Misaka Scan installation is running.");
                } catch (AbandonedMutexException) { }
                try { return Install(); }
                finally { gate.ReleaseMutex(); }
            }
        }
        catch (System.ComponentModel.Win32Exception error)
        {
            if (error.NativeErrorCode == 1223) return 1223;
            if (args.Length == 0) MessageBox.Show(error.Message, SetupTitle, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
        catch (Exception error)
        {
            if (args.Length == 0) MessageBox.Show(error.Message, SetupTitle, MessageBoxButtons.OK, MessageBoxIcon.Error);
            else if (args.Length == 2 && Directory.Exists(args[1]))
                File.WriteAllText(Path.Combine(args[1], "extraction-error.txt"), error.ToString());
            return 1;
        }
    }

    private static string Within(string destination, string relative)
    {
        string root = Path.GetFullPath(destination).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        string path = Path.GetFullPath(Path.Combine(root, relative));
        if (!path.StartsWith(root, StringComparison.OrdinalIgnoreCase) || path.Length == root.Length)
            throw new InvalidDataException("Invalid installer path.");
        return path;
    }

    private static ZipArchive OpenPayload()
    {
        var data = Assembly.GetExecutingAssembly().GetManifestResourceStream("MisakaScan.Payload.zip");
        if (data == null) throw new InvalidDataException("The installer payload is missing.");
        try { return new ZipArchive(data, ZipArchiveMode.Read); }
        catch { data.Dispose(); throw; }
    }

    private static void ExtractEntry(ZipArchiveEntry entry, string destination)
    {
        if (entry == null) throw new InvalidDataException("The installer payload is incomplete.");
        string output = ExtendedPath(Within(destination, entry.FullName));
        Directory.CreateDirectory(Path.GetDirectoryName(output));
        entry.ExtractToFile(output);
    }

    // null exports the complete archive. Installation stages only the first
    // set of files needed by its path. Upgrade cabinets are fetched on demand.
    private static void Extract(string destination, bool? upgrading = null)
    {
        Directory.CreateDirectory(destination);
        using (var archive = OpenPayload())
        {
            foreach (var entry in archive.Entries)
            {
                bool installOnly = entry.FullName.StartsWith("setup/", StringComparison.Ordinal);
                bool upgradeOnly = entry.FullName.StartsWith("upgrade", StringComparison.Ordinal) ||
                    entry.FullName == "retired.sha256";
                if ((upgrading == true && installOnly) || (upgrading == false && upgradeOnly)) continue;
                ExtractEntry(entry, destination);
            }
        }
    }

    private static string ExtendedPath(string path)
    {
        return path.StartsWith(@"\\", StringComparison.Ordinal)
            ? @"\\?\UNC\" + path.Substring(2) : @"\\?\" + path;
    }

    private static int Install()
    {
        string stagingRoot = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        string staging = Path.Combine(stagingRoot, "MisakaScan-Setup-" + Guid.NewGuid().ToString("N"));
        string finalTools = Path.Combine(AppPath, "MisakaScanTools");
        try
        {
            bool upgrading = File.Exists(Path.Combine(AppPath, "Escndv.exe"));
            Extract(staging, upgrading);
            if (upgrading)
            {
                Upgrade(staging, AppPath);
                return 0;
            }
            if (Directory.Exists(finalTools) || File.Exists(finalTools))
                throw new IOException("The Misaka Scan installation is incomplete.");
            string setup = Path.Combine(staging, "setup", "Setup.exe");
            using (var child = Process.Start(new ProcessStartInfo(setup) {
                WorkingDirectory = Path.GetDirectoryName(setup), UseShellExecute = false
            }))
            {
                child.WaitForExit();
                if (child.ExitCode != 0 && child.ExitCode != 3010) return child.ExitCode;
                if (!File.Exists(Path.Combine(AppPath, "Escndv.exe")) ||
                    !File.Exists(Path.Combine(AppPath, "es00eb", "Esui.dll")))
                    throw new IOException("The Epson installation did not complete.");
                VerifyInstalled(staging, AppPath);
                string stagedTools = Path.Combine(staging, "MisakaScanTools");
                if (Directory.Exists(stagedTools)) InstallTools(stagedTools, finalTools);
                return child.ExitCode;
            }
        }
        finally
        {
            Clean(staging, stagingRoot, "MisakaScan-Setup-");
        }
    }

    private static string Digest(string path)
    {
        using (var stream = File.OpenRead(path))
        using (var sha = System.Security.Cryptography.SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
    }

    private sealed class UpgradeFile
    {
        internal string Cabinet, Member, Target, Expected;
        internal bool Replace;
    }

    private static void ReadDigestRow(string row, out string digest, out string relative)
    {
        int space = row.IndexOf(' ');
        if (space != 64 || space + 1 == row.Length)
            throw new InvalidDataException("Invalid installer checksum entry.");
        digest = row.Substring(0, space);
        relative = row.Substring(space + 1);
    }

    private static List<UpgradeFile> PlanUpgrade(string staging, string app)
    {
        var required = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (string row in File.ReadLines(Path.Combine(staging, "installed.sha256")))
        {
            string digest, relative;
            ReadDigestRow(row, out digest, out relative);
            required.Add(relative);
        }
        var plan = new List<UpgradeFile>();
        foreach (string line in File.ReadLines(Path.Combine(staging, "upgrade.tsv")))
        {
            string[] row = line.Split('\t');
            if (row.Length != 4 || row[0].Length != 64 || row[2].Length == 0 ||
                !row[1].StartsWith("setup/", StringComparison.Ordinal) ||
                !row[1].EndsWith(".cab", StringComparison.OrdinalIgnoreCase) ||
                (row[2] != Path.GetFileName(row[2])) || row[2] == "." || row[2] == "..")
                throw new InvalidDataException("Invalid installer upgrade entry.");
            string target = Within(app, row[3]);
            bool exists = File.Exists(target);
            if (!exists && !required.Contains(row[3])) continue;
            if (exists && Digest(target) == row[0]) continue;
            if (Directory.Exists(target) || !Directory.Exists(Path.GetDirectoryName(target)))
                throw new IOException("Cannot update " + row[3] + ".");
            plan.Add(new UpgradeFile {
                Cabinet = row[1], Member = row[2], Target = target, Expected = row[0], Replace = exists
            });
        }
        return plan;
    }

    private static void ExpandCabinet(string cabinet, string destination)
    {
        Directory.CreateDirectory(destination);
        string expand = Path.Combine(Environment.SystemDirectory, "expand.exe");
        var launch = new ProcessStartInfo(expand, "-F:* \"" + cabinet + "\" \"" + destination + "\"") {
            UseShellExecute = false, CreateNoWindow = true
        };
        using (var process = Process.Start(launch))
        {
            process.WaitForExit();
            if (process.ExitCode != 0)
                throw new IOException("Cannot read installation cabinet " + Path.GetFileName(cabinet) + ".");
        }
    }

    private static void Upgrade(string staging, string app)
    {
        string ui = Path.Combine(app, "es00eb", "Esui.dll");
        var supported = new HashSet<string>(File.ReadAllLines(Path.Combine(staging, "upgrade-bases.txt")));
        if (!File.Exists(ui) || !supported.Contains(Digest(ui)))
            throw new IOException("This upgrade requires a supported Epson Scan 3.9.2.4 or Misaka Scan installation.");
        foreach (string name in new[] {"escndv", "escfg", "CaptureV550", "TwainV550", "MisakaScanLauncher"})
        {
            var processes = Process.GetProcessesByName(name);
            bool open = processes.Length != 0;
            foreach (var process in processes) process.Dispose();
            if (open) throw new IOException("Close Misaka Scan and its scan tools, then run Setup again.");
        }
        string pending = Path.Combine(app, "MisakaScan-Upgrade-" + Guid.NewGuid().ToString("N"));
        string tools = Path.Combine(app, "MisakaScanTools");
        string oldTools = Path.Combine(pending, "old-tools");
        string newTools = Path.Combine(staging, "MisakaScanTools");
        bool hasNewTools = Directory.Exists(newTools);
        var changes = new List<Tuple<string, string, string>>();
        var retired = new List<Tuple<string, string>>();
        int replaced = 0;
        bool savedTools = false, installedTools = false, keepBackup = false;
        Directory.CreateDirectory(pending);
        try
        {
            if (hasNewTools && !String.Equals(Path.GetPathRoot(newTools), Path.GetPathRoot(tools), StringComparison.OrdinalIgnoreCase))
                throw new IOException("The staged tools must be available on the application drive.");
            if (File.Exists(tools) || (Directory.Exists(tools) && (File.GetAttributes(tools) & FileAttributes.ReparsePoint) != 0))
                throw new IOException("The previous scan tools are not in a normal application directory.");
            using (var archive = OpenPayload())
            {
                int index = 0;
                foreach (var group in PlanUpgrade(staging, app).GroupBy(file => file.Cabinet))
                {
                    string cabinet = Within(staging, group.Key);
                    if (!File.Exists(cabinet)) ExtractEntry(archive.GetEntry(group.Key), staging);
                    string expanded = Path.Combine(pending, "cabinet-" + index++);
                    ExpandCabinet(cabinet, expanded);
                    foreach (var file in group)
                    {
                        string replacement = Path.Combine(expanded, file.Member);
                        if (Digest(replacement) != file.Expected)
                            throw new IOException("Invalid upgrade file: " + file.Member);
                        changes.Add(Tuple.Create(file.Target, replacement,
                            file.Replace ? Path.Combine(pending, changes.Count + ".bak") : null));
                    }
                }
            }
            foreach (var change in changes)
            {
                if (change.Item3 == null) File.Move(change.Item2, change.Item1);
                else File.Replace(change.Item2, change.Item1, change.Item3);
                replaced++;
            }
            foreach (string row in File.ReadLines(Path.Combine(staging, "retired.sha256")))
            {
                string expected, relative;
                ReadDigestRow(row, out expected, out relative);
                string target = Within(app, relative);
                // Keep third-party or user-modified files. The format loader
                // only opens the five supported built-in encoders.
                if (!File.Exists(target) || Digest(target) != expected) continue;
                string previous = Path.Combine(pending, retired.Count + ".retired");
                File.Move(target, previous);
                retired.Add(Tuple.Create(target, previous));
            }
            if (Directory.Exists(tools)) { Directory.Move(tools, oldTools); savedTools = true; }
            if (hasNewTools)
            {
                Directory.Move(newTools, tools);
                installedTools = true;
            }
            VerifyInstalled(staging, app);
            if (savedTools && !hasNewTools)
            {
                // Leave the retired folder outside the application so user-added
                // files are kept. On failure, the normal rollback can restore it.
                string archive = Path.Combine(Path.GetDirectoryName(app), "MisakaScanTools-backup-" + Guid.NewGuid().ToString("N"));
                Directory.Move(oldTools, archive);
                savedTools = false;
            }
        }
        catch (Exception error)
        {
            try
            {
                if (installedTools) Directory.Move(tools, newTools);
                if (savedTools) Directory.Move(oldTools, tools);
                for (int i = retired.Count - 1; i >= 0; i--)
                    File.Move(retired[i].Item2, retired[i].Item1);
                for (int i = replaced - 1; i >= 0; i--)
                {
                    if (changes[i].Item3 == null) File.Delete(changes[i].Item1);
                    else File.Replace(changes[i].Item3, changes[i].Item1, null);
                }
            }
            catch (Exception rollback)
            {
                keepBackup = true;
                throw new IOException("Upgrade rollback failed. Recovery files: " + pending, new AggregateException(error, rollback));
            }
            throw;
        }
        finally { if (!keepBackup) Clean(pending, app, "MisakaScan-Upgrade-"); }
    }

    private static void VerifyInstalled(string staging, string app)
    {
        foreach (string row in File.ReadLines(Path.Combine(staging, "installed.sha256")))
        {
            string expected, relative;
            ReadDigestRow(row, out expected, out relative);
            string path = Within(app, relative);
            if (!File.Exists(path) || Digest(path) != expected)
                throw new IOException("Installed file verification failed: " + Path.GetFileName(path));
        }
    }

    private static void InstallTools(string source, string target)
    {
        string pending = target + "-" + Guid.NewGuid().ToString("N");
        Directory.CreateDirectory(pending);
        try
        {
            var prefix = source.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
            foreach (string file in Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories))
            {
                string output = Path.Combine(pending, file.Substring(prefix.Length));
                Directory.CreateDirectory(ExtendedPath(Path.GetDirectoryName(output)));
                File.Copy(ExtendedPath(file), ExtendedPath(output));
            }
            Directory.Move(pending, target);
        }
        finally
        {
            Clean(pending, Path.GetDirectoryName(target), Path.GetFileName(target) + "-");
        }
    }

    private static void Clean(string path, string parent, string prefix)
    {
        if (!Directory.Exists(path)) return;
        var location = new DirectoryInfo(Path.GetFullPath(path));
        if (!String.Equals(location.Parent.FullName, Path.GetFullPath(parent), StringComparison.OrdinalIgnoreCase) ||
            !location.Name.StartsWith(prefix, StringComparison.Ordinal) ||
            (location.Attributes & FileAttributes.ReparsePoint) != 0)
            throw new IOException("Unexpected setup cleanup directory.");
        Directory.Delete(ExtendedPath(location.FullName), true);
    }
}
