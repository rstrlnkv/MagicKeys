// SPDX-License-Identifier: GPL-3.0-or-later
using System;
using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.IO;
using System.Reflection;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
using Microsoft.Win32;

namespace WindowsDelivery
{
    // One authorized machine-wide transaction, scoped to the initiating user.
    // Neither the registry nor the command line selects a package or a script.
    internal static class MigrationStartup
    {
        internal const string Arm = "--arm-migration";
        internal const string Recover = "--recover-migration";
        private const string Once = @"Software\Microsoft\Windows\CurrentVersion\RunOnce";

        [DllImport("kernel32.dll")]
        private static extern ulong GetTickCount64();

        // A second claim is possible only across a boot boundary and only
        // after an interrupted, verified recovery. A completed result is final.
        internal static int Claim(string phase, string binding, string previous, bool retried,
                                  bool finished, long boot)
        {
            if (retried || finished || (phase != "detaching" && phase != "installing" &&
                phase != "restoring" && phase != "failed")) return 0;
            if (previous == null) return 1;
            string prefix = binding + "|";
            long ticks;
            if (!previous.StartsWith(prefix, StringComparison.Ordinal) ||
                !long.TryParse(previous.Substring(prefix.Length), NumberStyles.None,
                               CultureInfo.InvariantCulture, out ticks) || ticks <= 0 || ticks >= boot)
                return 0;
            return 2;
        }

        private static string Digest(Stream input)
        {
            using (var sha = SHA256.Create())
                return BitConverter.ToString(sha.ComputeHash(input)).Replace("-", "");
        }

        private static void Plain(string path)
        {
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
                throw new InvalidDataException("Linked recovery path.");
        }

        private static void Save(string path, string value)
        {
            byte[] data = Encoding.ASCII.GetBytes(value);
            using (var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                file.Write(data, 0, data.Length);
                file.Flush(true);
            }
        }

        private static string Field(string path, string field)
        {
            Plain(path);
            var data = new JavaScriptSerializer().Deserialize<System.Collections.Generic.Dictionary<string, object>>(
                File.ReadAllText(path));
            return (string)data[field];
        }

        internal static int Run(string product, string[] args)
        {
            try
            {
                if (args.Length != 3 || (args[0] != Arm && args[0] != Recover) ||
                    !Regex.IsMatch(args[1], @"\A[0-9a-f]{32}\z") ||
                    !Regex.IsMatch(args[2], @"\A[0-9A-F]{64}\z") || !Environment.Is64BitProcess) return 2;
                string attempt = args[1], hash = args[2];
                string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), product + ".Migration");
                string folder = Path.Combine(root, attempt);
                string image = Path.Combine(folder, "Recover.exe");
                string script = Path.Combine(folder, "Migration.ps1");
                string manifest = Path.Combine(folder, "manifest.json");
                string journal = Path.Combine(folder, "state.json");
                string ticket = Path.Combine(folder, "auto.pending");
                string result = Path.Combine(folder, "auto.result");
                string key = "!" + product + ".Migration." + attempt;
                string command = "\"" + image + "\" " + Recover + " " + attempt + " " + hash;
                if (command.Length >= 260 || !String.Equals(Assembly.GetEntryAssembly().Location, image,
                        StringComparison.OrdinalIgnoreCase)) return 3;
                Plain(root);
                Plain(folder);
                Plain(image);
                Plain(manifest);
                Plain(script);
                using (var identity = WindowsIdentity.GetCurrent())
                using (var plan = File.OpenRead(manifest))
                using (var self = File.OpenRead(image))
                using (var controller = File.OpenRead(script))
                using (var embedded = Assembly.GetEntryAssembly().GetManifestResourceStream("WindowsDelivery.Migration"))
                {
                    if (identity.User == null || Digest(plan) != hash || Field(manifest, "product") != product ||
                        Field(manifest, "attempt") != attempt || Digest(self) != Field(manifest, "oldExe") ||
                        embedded == null || Digest(controller) != Digest(embedded) ||
                        Field(journal, "attempt") != attempt || Field(journal, "manifest") != hash) return 4;
                    string phase = Field(journal, "phase");
                    string binding = identity.User.Value + "|" + attempt + "|" + hash;
                    if (args[0] == Arm)
                    {
                        if (phase != "detaching" || File.Exists(result)) return 5;
                        Save(ticket, binding);
                        using (var once = Registry.CurrentUser.CreateSubKey(Once))
                        {
                            if (once.GetValue(key) != null) return 6;
                            once.SetValue(key, command, RegistryValueKind.String);
                            once.Flush();
                            return (string)once.GetValue(key) == command ? 0 : 7;
                        }
                    }
                    Plain(ticket);
                    if (File.ReadAllText(ticket) != binding || File.Exists(result) ||
                        phase == "complete" || phase == "restored") return 8;
                    // Defer removal until the command exits. Do not write to
                    // RunOnce while it is being processed. A live controller
                    // owns the exclusive lock and must not be interrupted.
                    using (var once = Registry.CurrentUser.OpenSubKey(Once))
                        if (once == null || (string)once.GetValue(key) != command) return 8;
                    string gate = Path.Combine(root, "lock");
                    Plain(gate);
                    using (File.OpenRead(gate)) { }
                    string first = Path.Combine(folder, "auto.started");
                    string second = Path.Combine(folder, "auto.retry");
                    string prior = null;
                    if (File.Exists(first)) { Plain(first); prior = File.ReadAllText(first); }
                    long boot = DateTime.UtcNow.Ticks - checked((long)GetTickCount64() * TimeSpan.TicksPerMillisecond);
                    int claim = Claim(phase, binding, prior, File.Exists(second), File.Exists(result), boot);
                    if (claim == 0) return 8;
                    if (!new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator))
                    {
                        // Only request normal Windows consent for this exact helper.
                        // A different account fails the SID check above on re-entry.
                        var request = new ProcessStartInfo(image, Recover + " " + attempt + " " + hash) {
                            WorkingDirectory = folder, UseShellExecute = true, Verb = "runas"
                        };
                        using (var elevated = Process.Start(request))
                        {
                            elevated.WaitForExit();
                            return elevated.ExitCode;
                        }
                    }
                    // CreateNew makes the claim exclusive across concurrent launches.
                    string receipt = claim == 1 ? first : second;
                    Save(receipt, binding + "|" + DateTime.UtcNow.Ticks);
                    var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory,
                        @"WindowsPowerShell\v1.0\powershell.exe"));
                    start.WorkingDirectory = folder;
                    start.UseShellExecute = false;
                    start.CreateNoWindow = true;
                    start.Arguments = "-NoProfile -NonInteractive -File \"" + script + "\" -Product " + product +
                        " -Action Resume -Automatic -Attempt " + attempt + " -ManifestHash " + hash;
                    int code;
                    using (var child = Process.Start(start))
                    {
                        child.WaitForExit();
                        code = child.ExitCode;
                    }
                    string terminal = Field(journal, "phase");
                    if (code == 0 && terminal != "restored" && terminal != "complete") code = 9;
                    Save(result, attempt + "|" + hash + "|" + terminal + "|" + code);
                    return code;
                }
            }
            catch (Exception) { return 1; }
        }
    }
}
