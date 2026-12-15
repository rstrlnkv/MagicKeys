// SPDX-License-Identifier: GPL-3.0-or-later
// No network, UI, installer, registry or product settings.
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;

namespace WindowsDelivery
{
    internal static class DeliveryTests
    {
        private static int assertions;
        private static void Expect(bool condition, string what)
        {
            assertions++;
            if (!condition) throw new Exception(what);
        }

        private sealed class Fixture
        {
            internal DateTime Now = new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            internal string Tag = "v2", Failure;
            internal int Reads, Transfers, Discards, Notifications;
            internal uint Cost = 1;
            internal bool LateCancel, Drop;
            internal readonly UpdateSession<string> Session;

            internal Fixture()
            {
                Session = new UpdateSession<string>(Read, Stage, file => Discards++, tag => tag,
                    run => run(), () => Cost, () => Now, run => run());
                Session.Notify += tag => Notifications++;
            }

            private string Read(string channel, out string error)
            {
                Reads++;
                Session.Poll();
                error = Failure;
                return Tag;
            }

            private string Stage(string release, Transfer transfer, out string error)
            {
                Transfers++;
                error = null;
                Session.Poll();
                if (Drop) { Cost = 2; transfer.Allowed(); return null; }
                if (LateCancel) Session.Cancel();
                return release + ".msi";
            }
        }

        private static void Schedule()
        {
            var f = new Fixture();
            var session = f.Session;
            session.Configure("stable", false, false, false, null);
            session.Poll();
            Expect(f.Reads == 0, "Manual only");
            session.Check();
            Expect(f.Reads == 1 && f.Transfers == 0, "Manual check");
            session.Configure("stable", false, true, false, f.Now.AddHours(-23));
            session.Poll();
            Expect(f.Reads == 1, "Stable not due");
            f.Now = f.Now.AddHours(1);
            f.Tag = "v3";
            session.Poll();
            Expect(f.Reads == 2 && f.Notifications == 1 && f.Transfers == 0, "Notification only");
            f.Now = f.Now.AddDays(9);
            session.Poll();
            session.Poll();
            Expect(f.Reads == 3 && f.Notifications == 1, "Wake and deduplicate");
            session.Configure("dev", true, true, false, f.Now.AddHours(-1));
            session.Poll();
            Expect(f.Reads == 3, "Dev not due");
            f.Now = f.Now.AddHours(1);
            f.Failure = "rate limited";
            session.Poll();
            f.Now = f.Now.AddMinutes(59);
            session.Poll();
            Expect(f.Reads == 4 && session.Error == f.Failure && session.Offer == null, "Dev and backoff");
            f.Failure = null;
            f.Now = f.Now.AddMinutes(1);
            session.Poll();
            Expect(f.Reads == 5 && session.Error == null, "Retry after one hour");
            f.Now = f.Now.AddDays(-1);
            session.Poll();
            session.Poll();
            Expect(f.Reads == 6, "Clock rollback catches up once");
        }

        private static void Transfers()
        {
            foreach (uint value in new uint[] { 0, 2, 4, 0x10001, 0x40001, UInt32.MaxValue })
            {
                var f = new Fixture { Cost = value };
                var session = f.Session;
                session.Configure("stable", false, true, true, null);
                session.Poll();
                session.Poll();
                Expect(session.Waiting && f.Transfers == 0 && f.Reads == 1, "Deferred " + value);
                f.Tag = "v3";
                f.Cost = 1;
                session.Poll();
                Expect(session.Ready && !session.Installing && session.Offer == "v3" &&
                       f.Transfers == 1 && f.Reads == 2, "Fresh release on resume");
                bool taken = false;
                session.Take("v2", "stale", file => taken = true);
                Expect(!taken, "Reject stale confirmation");
                session.Configure("dev", true, true, true, null);
                session.Take("v3", "stale", file => taken = true);
                Expect(!session.Ready && f.Discards == 1 && !taken, "Changed feed");
            }
            var cancel = new Fixture { Cost = 2 };
            var job = cancel.Session;
            job.Configure("dev", true, true, true, null);
            job.Poll();
            job.Cancel();
            cancel.Cost = 1;
            job.Poll();
            job.Check();
            Expect(!job.Waiting && cancel.Transfers == 0, "Cancel stops retries");
            cancel.Cost = 2;
            cancel.LateCancel = true;
            job.Start();
            Expect(!job.Ready && cancel.Discards == 1, "Cancel at handoff");
            cancel.LateCancel = false;
            job.Start();
            Expect(job.Ready && !job.Installing, "Explicit manual download");
            var received = new List<string>();
            job.Take(job.Offer, "stale", received.Add);
            job.Take(job.Offer, "stale", received.Add);
            Expect(received.Count == 1 && received[0] == "v2.msi", "One explicit handoff");
            job.Installed("rejected");
            Expect(!job.Launched && !job.Ready && job.Error == "rejected", "Rejected install");
            var flap = new Fixture { Drop = true };
            flap.Session.Configure("dev", true, true, true, null);
            for (int i = 0; i < 10; i++) { flap.Cost = 1; flap.Session.Poll(); }
            Expect(flap.Transfers == 3 && !flap.Session.Waiting, "Bounded interrupted transfers");
            var revoked = new Fixture { Cost = 0 };
            revoked.Session.Configure("dev", true, true, true, null);
            revoked.Session.Poll();
            revoked.Tag = null;
            revoked.Cost = 1;
            revoked.Session.Poll();
            Expect(revoked.Transfers == 0 && revoked.Session.Current, "Withdrawn before resume");
            foreach (string changed in new string[] { "v3", null, "offline" })
            {
                var old = new Fixture();
                old.Session.Configure("dev", true, true, true, null);
                old.Session.Poll();
                old.Tag = changed;
                if (changed == "offline") old.Failure = "offline";
                old.Session.Take(old.Session.Offer, "stale", received.Add);
                Expect(!old.Session.Ready && received.Count == 1 && old.Discards == 1 &&
                       old.Session.Error != null, "Reject changed or unavailable cached release");
            }
            using (var missing = new Transfer(true, delegate { throw new Exception(); }))
                Expect(!missing.Allowed() && missing.Deferred, "System API unavailable");
        }

        private static void LateCancellation()
        {
            var queue = new Queue<Action>();
            int discarded = 0;
            var job = new UpdateSession<string>(
                delegate(string channel, out string error) { error = null; return "v2"; },
                delegate(string release, Transfer transfer, out string error)
                {
                    error = null;
                    transfer.Report("100%");
                    return "staged.msi";
                },
                file => discarded++, release => release, queue.Enqueue, () => 1, null, run => run());
            job.Configure("stable", false, true, true, null);
            job.Poll();
            queue.Dequeue()();
            Expect(queue.Count == 2 && job.CanCancel, "Progress and verified file queued");
            job.Cancel();
            while (queue.Count != 0) queue.Dequeue()();
            Expect(job.Progress == null && !job.Ready && discarded == 1, "Late cancellation discards queued file");
        }

        private static void Transport()
        {
            const string address = "https://github.com/acme/App/releases/download/v1/App.msi";
            Expect(Transfer.Source(new Uri(address), "acme", "App", "v1", "App.msi"), "Bound source");
            foreach (var url in new[] { address + "?bad", address.Replace("acme", "other"),
                address.Replace("v1", "v2"), address.Replace(".msi", ".exe"), address.Replace("https", "http"),
                address.Replace("github.com", "user@github.com"), address.Replace("github.com", "github.com:444") })
                Expect(!Transfer.Source(new Uri(url), "acme", "App", "v1", "App.msi"), "Reject " + url);
            string cdn = "https://release-assets.githubusercontent.com";
            Expect(Transfer.Storage(new Uri(cdn + "/asset?sig=example")), "HTTPS release storage");
            foreach (var url in new[] { cdn + ".invalid/", cdn + ":444/", "http://release-assets.githubusercontent.com",
                "https://user@release-assets.githubusercontent.com", "https://example.invalid", "file:///test" })
                Expect(!Transfer.Storage(new Uri(url)), "Reject redirect " + url);
            var data = new byte[1024 * 1024 + 1];
            using (var transfer = new Transfer(false, () => 0))
            {
                string progress = "";
                transfer.Report = text => progress = text;
                transfer.Copy(new MemoryStream(data), Stream.Null, data.Length);
                Expect(progress == "100%", "Progress");
                foreach (long invalid in new long[] { data.Length - 1, data.Length + 1, Int64.MaxValue })
                {
                    bool rejected = false;
                    try { transfer.Copy(new MemoryStream(data), Stream.Null, invalid); }
                    catch (WebException) { rejected = true; }
                    Expect(rejected, "Length " + invalid);
                }
            }
            uint cost = 1;
            using (var transfer = new Transfer(true, () => cost))
            {
                transfer.Report = text => cost = 2;
                bool interrupted = false;
                try { transfer.Copy(new MemoryStream(data), Stream.Null, data.Length); }
                catch (OperationCanceledException) { interrupted = true; }
                Expect(interrupted && transfer.Deferred, "Metering changed while reading");
            }
            using (var transfer = new Transfer(false, () => 1))
            {
                transfer.Report = text => transfer.Cancel();
                bool interrupted = false;
                try { transfer.Copy(new MemoryStream(data), Stream.Null, data.Length); }
                catch (OperationCanceledException) { interrupted = true; }
                Expect(interrupted && transfer.Cancelled && !transfer.Deferred, "Manual cancellation");
            }
        }

        private static void Package()
        {
            var expected = new Version(1, 3, 5);
            string family = Guid.NewGuid().ToString();
            Expect(ReleasePolicy.MatchesMsi(expected, "1.3.5", family, family), "Expected package");
            Expect(!ReleasePolicy.MatchesMsi(expected, "1.3.5", Guid.NewGuid().ToString(), family), "Unrelated MSI");
            Expect(!ReleasePolicy.MatchesMsi(expected, "1.3.4", family, family), "Wrong package version");
            string file = Path.GetTempFileName();
            try
            {
                var handle = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read);
                using (handle)
                {
                    Expect(Transfer.MatchesLock(handle, file), "Held file");
                    Expect(!Transfer.MatchesLock(handle, file + ".other"), "Wrong path");
                    if (Environment.OSVersion.Platform == PlatformID.Win32NT)
                    {
                        bool blocked = false;
                        try { using (File.OpenWrite(file)) { } }
                        catch (IOException) { blocked = true; }
                        Expect(blocked, "Locked file cannot be rewritten");
                    }
                }
                Expect(!Transfer.MatchesLock(handle, file), "Lost lock");
            }
            finally { File.Delete(file); }
        }

        private static int Handoff(string[] args)
        {
            const string product = "DeliveryTest";
            if (args[0] == MsiHandoff.Switch)
                return MsiHandoff.Run(product, args[1], path => File.ReadAllText(path) != "invalid", delegate(string path)
                {
                    if (File.ReadAllText(path) == "launch-error") throw new IOException("Test launch failure");
                    bool locked = false;
                    try { using (File.OpenWrite(path)) { } } catch (IOException) { locked = true; }
                    File.WriteAllText(path + ".tmp", locked ? "locked" : "unlocked");
                    File.Move(path + ".tmp", path + ".result");
                    return 0;
                });
            if (args[0] == "launch-error")
                Environment.SetEnvironmentVariable("DELIVERY_TEST_RESTART", args[1] + ".result");
            using (var handle = File.OpenRead(args[1]))
            {
                if (args[0] == "reject")
                {
                    try { MsiHandoff.Prepare(product, handle, () => true); }
                    catch (IOException) { return 0; }
                    return 7;
                }
                bool started = MsiHandoff.Prepare(product, handle, () => args[0] != "cancel");
                if (started != (args[0] != "cancel")) return 5;
                if (args[0] == "fail") return 9;
                if (args[0] == "fast") return 0;
                System.Threading.Thread.Sleep(400);
                if (File.Exists(args[1] + ".result")) return 6;
            }
            return 0;
        }

        private static void ExitOrder()
        {
            string root = Path.Combine(Path.GetTempPath(), "DeliveryTest-update");
            Directory.CreateDirectory(root);
            foreach (string mode in new[] { "reject", "cancel", "fail", "fast", "approve", "launch-error" })
            {
                string file = Path.Combine(root, "stage-" + Guid.NewGuid().ToString("N") + ".msi");
                File.WriteAllText(file, mode == "reject" ? "invalid" : mode);
                try
                {
                    var start = new System.Diagnostics.ProcessStartInfo(
                        System.Reflection.Assembly.GetEntryAssembly().Location, mode + " \"" + file + "\"");
                    start.UseShellExecute = false;
                    using (var parent = System.Diagnostics.Process.Start(start))
                        Expect(parent.WaitForExit(40000) && parent.ExitCode == (mode == "fail" ? 9 : 0), "Handoff parent " + mode);
                    if (mode == "approve" || mode == "fast" || mode == "launch-error")
                    {
                        for (int i = 0; i < 100 && !File.Exists(file + ".result"); i++) System.Threading.Thread.Sleep(100);
                        Expect(File.ReadAllText(file + ".result") == (mode == "launch-error" ? "reopened" : "locked"), "Handoff result " + mode);
                    }
                    else
                    {
                        System.Threading.Thread.Sleep(500);
                        Expect(!File.Exists(file + ".result"), "Refused handoff " + mode);
                    }
                }
                finally { File.Delete(file); File.Delete(file + ".result"); }
            }
        }

        private static void RecoveryClaims()
        {
            const string binding = "account|attempt|manifest";
            const string valid = binding + "|100";
            Expect(MigrationStartup.Claim("installing", binding, null, false, false, 1) == 1, "First claim");
            Expect(MigrationStartup.Claim("restoring", binding, valid, false, false, 101) == 2, "New boot");
            Expect(MigrationStartup.Claim("restoring", binding, valid, true, false, 101) == 0, "No third claim");
            Expect(MigrationStartup.Claim("restoring", binding, valid, false, true, 101) == 0, "Completed worker");
            foreach (string phase in new[] { "complete", "restored", "other", null })
                Expect(MigrationStartup.Claim(phase, binding, valid, false, false, 101) == 0, "Terminal or invalid phase");
            foreach (string other in new[] { "", "other|1", binding + "|-1", binding + "|0", binding + "|bad",
                                             binding + "|101", binding + "|102", valid + "|1" })
                Expect(MigrationStartup.Claim("restoring", binding, other, false, false, 101) == 0, "Foreign, invalid or current boot");
        }

        public static void Main(string[] args)
        {
            string restart = Environment.GetEnvironmentVariable("DELIVERY_TEST_RESTART");
            if (args.Length == 0 && !String.IsNullOrEmpty(restart))
            {
                File.WriteAllText(restart + ".tmp", "reopened");
                File.Move(restart + ".tmp", restart);
                return;
            }
            if (args.Length != 0) { Environment.ExitCode = Handoff(args); return; }
            if (Environment.OSVersion.Platform == PlatformID.Win32NT) ExitOrder();

            RecoveryClaims();
            Schedule();
            Transfers();
            LateCancellation();
            Transport();
            Package();
            Console.WriteLine("PASS {0} Windows update checks", assertions);
        }
    }
}
