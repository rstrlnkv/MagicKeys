// MagicKeys — настройка Apple Magic Keyboard для Windows.
// Copyright (C) 2026 r.strlnkv
// Свободная программа под GNU General Public License v3 или новее; см. LICENSE.

using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Web.Script.Serialization;

namespace MagicKeys
{
    // Отдельная утилита сборки. В MagicKeys.exe попадают только готовые значения.
    internal sealed class BuildMetadata
    {
        internal BuildChannel Channel;
        internal long Number;
        internal string BuildIdentifier;
        internal string Source, Request;

        private static string Letters(int n)
        {
            string result = "";
            while (n > 0)
            {
                n--;
                result = (char)('A' + n % 26) + result;
                n /= 26;
            }
            return result;
        }

        internal static string Identifier(Version v, long number, int revision)
        {
            return String.Format(CultureInfo.InvariantCulture, "{0}{1}{2:D2}{3}{4}{5}",
                v.Major, v.Minor >= 100 ? "M" : "", v.Minor, Letters(v.Build + 1), number,
                Letters(revision).ToLowerInvariant());
        }

        internal static BuildMetadata Resolve(string branch, string source, long count, string json)
        {
            Version version = BuildInfo.ProductVersion(BuildInfo.Version);
            if (version == null) throw new InvalidDataException("Invalid MSI ProductVersion.");

            // Счётчик Git — только для локальных сборок. Тег без флага GitHub не определяет канал.
            BuildChannel? local = null;
            if (branch == "dev") local = BuildChannel.Dev;
            if (branch == "beta") local = BuildChannel.Beta;
            if (branch == "stable") local = BuildChannel.Stable;
            if (json == null) return new BuildMetadata { Channel = local ?? BuildChannel.Dev, Number = count };

            var data = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(json);
            if (data == null) throw new InvalidDataException("Missing build metadata.");
            Func<string, object> field = key => data.ContainsKey(key) ? data[key] : null;
            string channel = field("channel") as string;
            string stage = field("stage") as string;
            bool stable = channel == "STABLE" && (stage == "STABLE" || stage == "RC");
            bool dev = channel == "DEV" && stage == "DEV";
            BuildChannel target = stable ? BuildChannel.Stable : BuildChannel.Dev;
            if ((!dev && !stable) || (local.HasValue && local.Value != target) ||
                field("status") as string != "reserved" || field("project") as string != "magickeys" ||
                field("platformCheck") as string != "msi" || field("sourceVersion") as string != BuildInfo.Version ||
                field("family") as string != BuildInfo.UpgradeCode || field("version") as string != BuildInfo.Version ||
                !System.Text.RegularExpressions.Regex.IsMatch(source ?? "", @"\A[a-f0-9]{40}\z") ||
                field("source") as string != source ||
                count <= 0 || !(field("gitCount") is int) || (int)field("gitCount") != count)
                throw new InvalidDataException("Reservation does not match this build.");

            object number = field("buildNumber");
            if (!(number is int || number is long) || Convert.ToInt64(number) < count ||
                !(field("revision") is int) || !(field("iteration") is int) || (int)field("iteration") < 1)
                throw new InvalidDataException("Invalid build number, iteration or revision.");
            long reserved = Convert.ToInt64(number);
            int iteration = (int)field("iteration");
            string prefix = "bid1-" + iteration.ToString(CultureInfo.InvariantCulture) + "-";
            string request = field("request") as string;
            if ((stable && iteration != 1) || request == null || request.Length <= prefix.Length ||
                request.Length > 100 || !request.StartsWith(prefix, StringComparison.Ordinal) ||
                !System.Text.RegularExpressions.Regex.IsMatch(request, @"\Abid1-[1-9][0-9]*-[A-Za-z0-9._-]+\z"))
                throw new InvalidDataException("Reservation request does not match the iteration.");
            int revision = (int)field("revision");
            string id = Identifier(version, reserved, revision);
            if ((dev ? revision < 1 : revision != 0) || field("buildIdentifier") as string != id)
                throw new InvalidDataException("Build identifier does not match the reservation.");
            return new BuildMetadata { Channel = target, Number = reserved, BuildIdentifier = id, Source = source, Request = request };
        }

        private static int Main(string[] args)
        {
            try
            {
                string path = Environment.GetEnvironmentVariable("MAGICKEYS_BUILD_METADATA");
                var build = Resolve(Environment.GetEnvironmentVariable("MK_BRANCH"),
                    Environment.GetEnvironmentVariable("MK_SOURCE"),
                    Int64.Parse(Environment.GetEnvironmentVariable("MK_COUNT"), CultureInfo.InvariantCulture),
                    String.IsNullOrEmpty(path) ? null : File.ReadAllText(path));
                File.WriteAllText(args[0],
                    "// Generated by scripts/build.cmd\r\nnamespace MagicKeys { internal static partial class BuildInfo {\r\n" +
                    "    public const string Number = \"" + build.Number.ToString(CultureInfo.InvariantCulture) + "\";\r\n" +
                    "    public const string DistributionId = \"" + build.BuildIdentifier + "\";\r\n" +
                    "    public const string DistributionSource = \"" + build.Source + "\";\r\n" +
                    "    public const string DistributionRequest = \"" + build.Request + "\";\r\n" +
                    "    public const string DistributionChannel = \"" + build.Channel.ToString().ToUpperInvariant() + "\";\r\n" +
                    "    public static readonly string BuildIdentifier = " +
                    (build.BuildIdentifier == null ? "null" : "\"" + build.BuildIdentifier + "\"") + ";\r\n" +
                    "    public static readonly BuildChannel Channel = BuildChannel." + build.Channel + ";\r\n} }\r\n");
                return 0;
            }
            catch (Exception e)
            {
                Console.Error.WriteLine("Build metadata: " + e.Message);
                return 1;
            }
        }
    }
}
