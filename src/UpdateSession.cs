// SPDX-License-Identifier: GPL-3.0-or-later
using System;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Threading;

namespace WindowsDelivery
{
    // One session per process. Only the dispatcher mutates the offer or consumes a
    // verified file. Background work has no installer or elevation callback.
    internal sealed class UpdateSession<T> where T : class
    {
        internal delegate T ReadFeed(string channel, out string error);
        internal delegate string StagePackage(T release, Transfer transfer, out string error);
        private readonly ReadFeed read;
        private readonly StagePackage stage;
        private readonly Action<string> discard;
        private readonly Func<T, string> identity;
        private readonly Action<Action> post;
        private readonly Action<Action> work;
        private readonly Func<uint> cost;
        private readonly Func<DateTime> now;
        private string channel, notified, cancelled, path;
        private DateTime? last, failed;
        private bool dev, checks, download, probing;
        private int interrupted;
        private Transfer active;

        internal event Action Changed = delegate { };
        internal event Action<DateTime> Checked = delegate { };
        internal event Action<T> Notify = delegate { };
        internal T Offer { get; private set; }
        internal string Error { get; private set; }
        internal string Progress { get; private set; }
        internal bool Current { get; private set; }
        internal bool Launched { get; private set; }
        internal bool Checking { get; private set; }
        internal bool Waiting { get; private set; }
        internal bool Installing { get; private set; }
        internal bool Ready { get { return path != null; } }
        internal bool Busy { get { return Checking || Installing || active != null; } }
        internal bool CanCancel { get { return !Checking && (Waiting || (active != null && !active.Cancelled)); } }

        internal UpdateSession(ReadFeed read, StagePackage stage, Action<string> discard,
                               Func<T, string> identity, Action<Action> post,
                               Func<uint> cost = null, Func<DateTime> now = null, Action<Action> work = null)
        {
            this.read = read;
            this.stage = stage;
            this.discard = discard;
            this.identity = identity;
            this.post = post;
            this.cost = cost ?? Transfer.WindowsCost;
            this.now = now ?? (() => DateTime.UtcNow);
            this.work = work ?? (job => ThreadPool.QueueUserWorkItem(delegate { job(); }));
        }

        // Settings are locked while checking or installing. Turning off background
        // downloads is always safe between worker runs, including while deferred.
        internal void Configure(string feed, bool isDev, bool autoCheck, bool autoDownload, DateTime? previous)
        {
            if (Busy) throw new InvalidOperationException();
            if (channel != feed)
            {
                ClearOffer();
                Current = Launched = false;
                failed = null;
                notified = cancelled = Error = null;
            }
            channel = feed;
            dev = isDev;
            checks = autoCheck;
            download = autoCheck && autoDownload;
            last = previous;
            if (!download) Waiting = false;
            Changed();
        }

        private void ClearOffer()
        {
            if (path != null) discard(path);
            path = null;
            Offer = null;
            interrupted = 0;
            Waiting = false;
            Progress = null;
        }

        internal void Poll()
        {
            if (Busy || !checks) return;
            DateTime utc = now();
            if (failed.HasValue && utc >= failed.Value && utc - failed.Value < TimeSpan.FromHours(1)) return;
            if (!last.HasValue || utc < last.Value || utc - last.Value >= TimeSpan.FromHours(dev ? 2 : 24))
                Check(true);
            else if (Waiting && download && !probing)
            {
                probing = true;
                work(delegate
                {
                    bool allowed;
                    using (var probe = new Transfer(true, cost)) allowed = probe.Allowed();
                    post(delegate
                    {
                        probing = false;
                        // Re-read the feed after suspension. The previous asset may
                        // have been superseded or withdrawn while we were offline.
                        if (allowed && Waiting) Check(true);
                    });
                });
            }
        }

        internal void Check(bool automatic = false)
        {
            if (Busy || (automatic && !checks)) return;
            Current = Launched = false;
            Checking = true;
            Error = null;
            Changed();
            work(delegate
            {
                string error;
                T result = read(channel, out error);
                post(delegate
                {
                    Checking = false;
                    Error = error;
                    if (error != null)
                    {
                        ClearOffer();
                        failed = now();
                        Changed();
                        return;
                    }
                    failed = null;
                    last = now();
                    Checked(last.Value);
                    string key = result == null ? null : identity(result);
                    if (Offer == null || identity(Offer) != key) ClearOffer();
                    Offer = result;
                    Current = result == null;
                    if (key != null && notified != key && automatic) Notify(result);
                    notified = key;
                    if (key != null && download && !Ready && cancelled != key) Start(true);
                    else Changed();
                });
            });
        }

        internal void Start(bool automatic = false)
        {
            if (Busy || Ready || Offer == null || (automatic && (!download || cancelled == identity(Offer)))) return;
            Waiting = false;
            Error = Progress = null;
            var transfer = new Transfer(automatic, cost);
            active = transfer;
            transfer.Report = value => post(delegate
            {
                if (active == transfer && !transfer.Cancelled) { Progress = value; Changed(); }
            });
            Changed();
            work(delegate
            {
                string error = null;
                bool started = transfer.Allowed();
                string file = started ? stage(Offer, transfer, out error) : null;
                post(delegate
                {
                    active = null;
                    Progress = null;
                    Waiting = !transfer.Cancelled && transfer.Deferred;
                    if (transfer.Cancelled || Waiting)
                    {
                        if (file != null) discard(file);
                        // A flapping connection should not repeatedly restart a large
                        // transfer. Leave the offer available for a manual download.
                        if (Waiting && started && ++interrupted >= 3)
                        {
                            cancelled = identity(Offer);
                            Waiting = false;
                        }
                    }
                    else { path = file; Error = error; }
                    transfer.Dispose();
                    Changed();
                });
            });
        }

        internal void Cancel()
        {
            if (!CanCancel) return;
            cancelled = identity(Offer);
            Waiting = false;
            if (active != null) active.Cancel();
            Changed();
        }

        // A dialog may have pumped messages. Confirm the exact selected object
        // and re-read its feed before giving the UI the still-held package.
        internal void Take(T selected, string stale, Action<string> accept)
        {
            if (Busy || !Ready || Offer != selected) return;
            Checking = true;
            Changed();
            work(delegate
            {
                string error;
                T result = read(channel, out error);
                post(delegate
                {
                    Checking = false;
                    if (error != null || result == null || identity(result) != identity(selected))
                    {
                        if (error != null) failed = now();
                        ClearOffer();
                        Error = error ?? stale;
                        Changed();
                        return;
                    }
                    last = now();
                    Checked(last.Value);
                    Installing = true;
                    string file = path;
                    path = null;
                    Changed();
                    accept(file);
                });
            });
        }

        internal void Installed(string error)
        {
            Installing = false;
            Error = String.IsNullOrEmpty(error) ? null : error;
            Launched = error == null;
            if (Launched) ClearOffer();
            Changed();
        }
    }

    internal sealed class Transfer : IDisposable
    {
        private readonly CancellationTokenSource stop = new CancellationTokenSource();
        private readonly Func<uint> cost;
        private readonly bool automatic;
        internal Action<string> Report = delegate { };
        internal bool Cancelled { get { return stop.IsCancellationRequested; } }
        internal bool Deferred { get; private set; }
        internal Transfer(bool automatic, Func<uint> cost) { this.automatic = automatic; this.cost = cost; }
        internal void Cancel() { stop.Cancel(); }
        public void Dispose() { stop.Dispose(); }

        // INetworkCostManager::GetCost(NULL) queries Windows' preferred internet
        // connection. Only NLM_CONNECTION_COST_UNRESTRICTED with no flags is safe.
        [ComImport, Guid("DCB00008-570F-4A9B-8D69-199FDBA5723B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface INetworkCostManager
        {
            [PreserveSig] int GetCost(out uint value, IntPtr destination);
        }

        internal static uint WindowsCost()
        {
            object manager = Activator.CreateInstance(Type.GetTypeFromCLSID(
                new Guid("DCB00C01-570F-4A9B-8D69-199FDBA5723B"), true));
            try
            {
                uint value;
                return ((INetworkCostManager)manager).GetCost(out value, IntPtr.Zero) == 0 ? value : 0;
            }
            finally { Marshal.ReleaseComObject(manager); }
        }

        internal bool Allowed()
        {
            if (Cancelled || Deferred) return false;
            if (!automatic) return true;
            try { Deferred = cost() != 1; }
            catch { Deferred = true; }
            return !Deferred && !Cancelled;
        }

        private const long Limit = 200L * 1024 * 1024;
        internal static bool MatchesLock(FileStream handle, string path)
        {
            return handle != null && handle.CanRead && handle.Name == path;
        }

        internal static bool Source(Uri url, string owner, string repo, string tag, string asset)
        {
            string expected = "https://github.com/" + owner + "/" + repo + "/releases/download/" + tag + "/" + asset;
            return url != null && url.IsAbsoluteUri && url.OriginalString == expected &&
                url.AbsoluteUri == expected && url.Host == "github.com" && url.UserInfo.Length == 0;
        }

        internal static bool Storage(Uri url)
        {
            return url != null && url.IsAbsoluteUri && url.Scheme == Uri.UriSchemeHttps && url.IsDefaultPort &&
                url.Host == "release-assets.githubusercontent.com" && url.UserInfo.Length == 0 &&
                url.Fragment.Length == 0;
        }

        internal void Fetch(Uri url, string path, string owner, string agent, string tag, string asset)
        {
            if (!Source(url, owner, agent, tag, asset)) throw new WebException();
            for (int hop = 0; hop < 5; hop++)
            {
                if (hop != 0 && !Storage(url)) throw new WebException();
                if (!Allowed()) throw new OperationCanceledException();
                var request = (HttpWebRequest)WebRequest.Create(url);
                request.UserAgent = agent;
                request.AllowAutoRedirect = false;
                request.Timeout = 15000;
                request.ReadWriteTimeout = 15000;
                using (stop.Token.Register(request.Abort))
                using (var response = (HttpWebResponse)request.GetResponse())
                {
                    int code = (int)response.StatusCode;
                    if (code >= 300 && code < 400)
                    {
                        string next = response.Headers["Location"];
                        if (String.IsNullOrEmpty(next) || !Uri.TryCreate(url, next, out url)) throw new WebException();
                        continue;
                    }
                    if (code != 200) throw new WebException();
                    using (Stream input = response.GetResponseStream())
                    using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                        Copy(input, output, response.ContentLength);
                    return;
                }
            }
            throw new WebException();
        }

        internal void Copy(Stream input, Stream output, long expected)
        {
            if (expected > Limit) throw new WebException();
            byte[] buffer = new byte[64 * 1024];
            long total = 0;
            string previous = null;
            // Bound COM traffic on fast connections. Recheck at least once per
            // MiB, and every quarter second while reads continue on slower links.
            var sample = System.Diagnostics.Stopwatch.StartNew();
            long sampled = -1024 * 1024;
            while (!Cancelled)
            {
                if (total - sampled >= 1024 * 1024 || sample.ElapsedMilliseconds >= 250)
                {
                    if (!Allowed()) break;
                    sampled = total;
                    sample.Restart();
                }
                int count;
                try { count = input.Read(buffer, 0, buffer.Length); }
                catch (IOException ex) { throw new WebException("Transfer interrupted", ex); }
                if (count == 0)
                {
                    if (!Allowed()) break;
                    if (total == 0 || (expected >= 0 && total != expected)) throw new WebException();
                    return;
                }
                total += count;
                if (total > Limit || (expected >= 0 && total > expected)) throw new WebException();
                if (Cancelled) break;
                output.Write(buffer, 0, count);
                string value = expected > 0 ? (total * 100 / expected) + "%" : (total / 1024 / 1024) + " MiB";
                if (value != previous) Report(value);
                previous = value;
            }
            throw new OperationCanceledException();
        }
    }
}

namespace WindowsDelivery
{
    using System.Diagnostics;
    using System.IO.Pipes;
    using System.Reflection;
    using System.Security.Cryptography;
    using System.Security.Principal;

    // Run the same managed image outside INSTALLFOLDER. The command line
    // contains only a switch and a random pipe name. A private pipe carries the already verified file.
    internal static class MsiHandoff
    {
        internal const string Switch = "--finish-msi";

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetNamedPipeServerProcessId(Microsoft.Win32.SafeHandles.SafePipeHandle pipe, out int pid);

        private static string Digest(Stream input)
        {
            input.Position = 0;
            using (var sha = SHA256.Create()) return Convert.ToBase64String(sha.ComputeHash(input));
        }

        private static string Image { get { return Assembly.GetEntryAssembly().Location; } }

        private static string FileId(string product, string path)
        {
            string id = Path.GetFileNameWithoutExtension(path);
            Guid value;
            if (!id.StartsWith("stage-", StringComparison.Ordinal) ||
                !Guid.TryParseExact(id.Substring(6), "N", out value) ||
                path != Package(product, value)) throw new InvalidDataException();
            return value.ToString("N");
        }

        private static string Package(string product, Guid id)
        {
            return Path.Combine(Path.GetTempPath(), product + "-update", "stage-" + id.ToString("N") + ".msi");
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetNamedPipeClientProcessId(Microsoft.Win32.SafeHandles.SafePipeHandle pipe, out int pid);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool CreateDirectory(string path, IntPtr security);

        // A privileged desktop process must never load its worker from user TEMP.
        private static string WorkerRoot()
        {
            using (var user = WindowsIdentity.GetCurrent())
            {
                if (new WindowsPrincipal(user).IsInRole(WindowsBuiltInRole.Administrator))
                    return Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            }
            return Path.GetTempPath();
        }

        // Retire only prior copies of this exact image. Leave active workers,
        // unrelated files and linked directories intact.
        private static void Retire(string root, string product)
        {
            string prefix = product + "-finish-";
            try
            {
                string expected;
                using (var source = File.OpenRead(Image)) expected = Digest(source);
                foreach (string dir in Directory.GetDirectories(root, prefix + "*"))
                {
                    Guid id;
                    if (!Guid.TryParseExact(Path.GetFileName(dir).Substring(prefix.Length), "N", out id) ||
                        (File.GetAttributes(dir) & FileAttributes.ReparsePoint) != 0) continue;
                    string path = Path.Combine(dir, "Finish.exe");
                    if (!File.Exists(path) || Directory.GetFileSystemEntries(dir).Length != 1 ||
                        (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) continue;
                    using (var file = File.OpenRead(path))
                        if (Digest(file) != expected) continue;
                    File.Delete(path);
                    Directory.Delete(dir, false);
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        // Only a new directory can host this copy. A previous attempt must
        // never supply a configuration file or a library to the runtime.
        internal static bool Prepare(string product, FileStream held, Func<bool> approve)
        {
            string id = FileId(product, held.Name);
            string hash = Digest(held);
            string nonce = Guid.NewGuid().ToString("N");
            string root = WorkerRoot();
            if (String.IsNullOrEmpty(root) || !Path.IsPathRooted(root)) throw new IOException("Missing worker root.");
            Retire(root, product);
            string dir = Path.Combine(root, product + "-finish-" + nonce);
            if (!CreateDirectory(dir, IntPtr.Zero)) throw new IOException("Cannot create worker directory.");
            string helper = Path.Combine(dir, "Finish.exe");
            File.Copy(Image, helper, false);
            using (var source = File.OpenRead(Image))
            using (var copy = File.OpenRead(helper))
            using (var pipe = new NamedPipeServerStream(nonce, PipeDirection.InOut, 1,
                                                       PipeTransmissionMode.Byte, PipeOptions.Asynchronous))
            {
                if (Digest(source) != Digest(copy)) throw new InvalidDataException();
                if (Directory.GetFileSystemEntries(dir).Length != 1 ||
                    (File.GetAttributes(dir) & FileAttributes.ReparsePoint) != 0) throw new InvalidDataException();
                var start = new ProcessStartInfo(helper, Switch + " " + nonce) {
                    UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Environment.SystemDirectory
                };
                using (var child = Process.Start(start))
                {
                    var connection = pipe.BeginWaitForConnection(null, null);
                    if (!connection.AsyncWaitHandle.WaitOne(15000)) throw new IOException("Worker did not connect.");
                    pipe.EndWaitForConnection(connection);
                    int pid;
                    if (!GetNamedPipeClientProcessId(pipe.SafePipeHandle, out pid) || pid != child.Id)
                        throw new IOException("Unexpected worker.");
                    var reader = new StreamReader(pipe);
                    var writer = new StreamWriter(pipe) { AutoFlush = true };
                    writer.WriteLine(id);
                    writer.WriteLine(hash);
                    var ready = reader.ReadLineAsync();
                    if (!ready.Wait(30000) || ready.Result != "ready")
                        throw new IOException("Worker could not verify the package.");
                    if (!approve()) return false;
                    writer.WriteLine("commit");
                    return true;
                }
            }
        }

        internal static int Run(string product, string key, Func<string, bool> verify, Func<string, int> install)
        {
            try
            {
                Guid nonce;
                if (!Guid.TryParseExact(key, "N", out nonce) ||
                    !String.Equals(Image, Path.Combine(WorkerRoot(), product + "-finish-" + nonce.ToString("N"), "Finish.exe"), StringComparison.OrdinalIgnoreCase))
                    return 1;
                using (var pipe = new NamedPipeClientStream(".", key, PipeDirection.InOut, PipeOptions.None,
                    System.Security.Principal.TokenImpersonationLevel.Identification))
                {
                    pipe.Connect(10000);
                    int pid;
                    if (!GetNamedPipeServerProcessId(pipe.SafePipeHandle, out pid) || pid <= 0) return 1;
                    using (var parent = Process.GetProcessById(pid))
                    {
                        // Retain a handle across the ready signal, even for an instant exit.
                        if (parent.Handle == IntPtr.Zero) return 1;
                        string original = parent.MainModule.FileName;
                        if (String.Equals(original, Image, StringComparison.OrdinalIgnoreCase)) return 1;
                        using (var source = File.OpenRead(original))
                        using (var copy = File.OpenRead(Image))
                            if (Digest(source) != Digest(copy)) return 1;
                        var reader = new StreamReader(pipe);
                        var writer = new StreamWriter(pipe) { AutoFlush = true };
                        Guid id;
                        if (!Guid.TryParseExact(reader.ReadLine(), "N", out id)) return 1;
                        string path = Package(product, id);
                        using (var locked = File.OpenRead(path))
                        {
                            if (Digest(locked) != reader.ReadLine() || !verify(path)) return 2;
                            writer.WriteLine("ready");
                            if (reader.ReadLine() != "commit" || !parent.WaitForExit(60000) || parent.ExitCode != 0) return 3;
                            int result;
                            try { result = install(path); }
                            catch { result = -1; }
                            if (result != 0 && result != 3010)
                            {
                                // Only reopen an unchanged original on cancellation or failure.
                                using (var source = File.OpenRead(original))
                                using (var copy = File.OpenRead(Image))
                                    if (Digest(source) == Digest(copy))
                                        Process.Start(new ProcessStartInfo(original) { UseShellExecute = false });
                            }
                            return result;
                        }
                    }
                }
            }
            catch { return 1; }
        }

        internal static int Install(string path, string relaunch)
        {
            var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "msiexec.exe"));
            start.Arguments = "/i \"" + path + "\" " + relaunch + "=1 /qb /norestart";
            start.UseShellExecute = true;
            using (var installer = Process.Start(start))
            {
                installer.WaitForExit();
                return installer.ExitCode;
            }
        }
    }
}
