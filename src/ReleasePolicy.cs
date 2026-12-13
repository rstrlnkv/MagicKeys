// SPDX-License-Identifier: GPL-3.0-or-later
// Dependency-free Windows offer policy, compatible with the .NET Framework C# 5 compiler.
using System;

namespace WindowsDelivery
{
    internal static class ReleasePolicy
    {
        // Both existing MSI readers can parse Beta ordering, but neither can install a Beta package.
        // An unrecognized stage must not become a Dev MSI just because GitHub marked it early.
        internal static bool AllowsMsi(string tag, bool early, bool devFeed, bool legacyBareDev)
        {
            if (String.IsNullOrEmpty(tag)) return false;
            int separator = tag.IndexOf('-');
            if (!early) return separator < 0;
            if (!devFeed) return false;
            if (separator < 0) return legacyBareDev;
            string suffix = tag.Substring(separator);
            return suffix.StartsWith("-alpha.", StringComparison.Ordinal) ||
                   (!legacyBareDev && suffix.StartsWith("-dev.", StringComparison.Ordinal));
        }

        // Call after parsing the candidate's canonical three-part base and validating its signature.
        internal static bool MatchesMsi(Version expected, string actual, string family, string expectedFamily)
        {
            Guid code;
            Guid wanted;
            return expected != null && expected.Build >= 0 && expected.Revision < 0 &&
                   expected.Major <= 255 && expected.Minor <= 255 && expected.Build <= 65535 &&
                   expected.ToString() == actual && Guid.TryParse(family, out code) &&
                   Guid.TryParse(expectedFamily, out wanted) && wanted != Guid.Empty && code == wanted;
        }
    }
}
