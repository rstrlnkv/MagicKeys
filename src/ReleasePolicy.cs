// SPDX-License-Identifier: GPL-3.0-or-later
// Dependency-free Windows offer policy, compatible with the .NET Framework C# 5 compiler.
using System;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace WindowsDelivery
{
    internal static class ReleasePolicy
    {
        // A successor is activated only by a reviewed bridge build for this product.
        // Never read signer policy from a release, a user setting or the package itself.
        private const string MagicKeysSuccessor = "";
        private const string DIIISPLSuccessor = "";

        [DllImport("wintrust.dll", ExactSpelling = true)]
        private static extern IntPtr WTHelperProvDataFromStateData(IntPtr state);
        [DllImport("wintrust.dll", ExactSpelling = true)]
        private static extern IntPtr WTHelperGetProvSignerFromChain(IntPtr data, uint index, bool counter, uint counterIndex);
        [DllImport("wintrust.dll", ExactSpelling = true)]
        private static extern IntPtr WTHelperGetProvCertFromChain(IntPtr signer, uint index);

        [StructLayout(LayoutKind.Sequential)]
        private struct CertificateHeader
        {
            public uint Size;
            public IntPtr Certificate;
        }

        // Use the leaf from the same live WinVerifyTrust decision, before WTD_STATEACTION_CLOSE.
        internal static bool TrustedSuccessor(string product, int verdict, IntPtr state)
        {
            string pin = product == "MagicKeys" ? MagicKeysSuccessor :
                         product == "DIIISPL" ? DIIISPLSuccessor : "";
            if (verdict != 0 || state == IntPtr.Zero || pin.Length != 64) return false;
            try
            {
                IntPtr data = WTHelperProvDataFromStateData(state);
                if (data == IntPtr.Zero) return false;
                IntPtr signer = WTHelperGetProvSignerFromChain(data, 0, false, 0);
                if (signer == IntPtr.Zero) return false;
                IntPtr leaf = WTHelperGetProvCertFromChain(signer, 0);
                if (leaf == IntPtr.Zero || Marshal.ReadInt32(leaf) < Marshal.SizeOf(typeof(CertificateHeader))) return false;
                var header = (CertificateHeader)Marshal.PtrToStructure(leaf, typeof(CertificateHeader));
                if (header.Certificate == IntPtr.Zero) return false;
                using (var certificate = new X509Certificate2(header.Certificate))
                using (var sha = SHA256.Create())
                {
                    string actual = BitConverter.ToString(sha.ComputeHash(certificate.RawData)).Replace("-", "");
                    return String.Equals(pin, actual, StringComparison.Ordinal);
                }
            }
            catch (Exception) { return false; }
        }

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
