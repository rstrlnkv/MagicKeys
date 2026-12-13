// Cancel only when Windows Installer has written the candidate EXE over the bridge.
// The hosted VM test checks the actual installation after MSI rollback, before retrying.
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

public static class MsiRollbackTest
{
    private delegate int Handler(IntPtr context, uint message, uint record);

    [DllImport("msi.dll")]
    private static extern uint MsiSetInternalUI(uint level, IntPtr owner);

    [DllImport("msi.dll")]
    private static extern uint MsiSetExternalUIRecord(Handler handler, uint filter, IntPtr context, out IntPtr previous);

    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    private static extern uint MsiInstallProduct(string path, string options);

    private static string Digest(string path)
    {
        using (var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (var sha = SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(file));
    }

    public static void CancelAfterReplacement(string msi, string installed, string candidate)
    {
        string expected = Digest(candidate);
        if (Digest(installed) == expected) throw new InvalidOperationException("Expected a different previous EXE.");
        bool cancelled = false;
        Handler progress = delegate {
            if (!cancelled && File.Exists(installed))
            {
                try { cancelled = Digest(installed) == expected; }
                catch (IOException) { return 1; } // Still being written.
                catch (UnauthorizedAccessException) { return 1; }
                if (cancelled) return 2; // IDCANCEL
            }
            return 1; // IDOK
        };

        IntPtr previous;
        const uint progressOnly = 1u << 10;
        uint oldLevel = MsiSetInternalUI(2, IntPtr.Zero); // INSTALLUILEVEL_NONE
        try
        {
            if (MsiSetExternalUIRecord(progress, progressOnly, IntPtr.Zero, out previous) != 0)
                throw new InvalidOperationException("Could not register MSI progress handler.");
            try
            {
                uint result = MsiInstallProduct(msi, "REBOOT=ReallySuppress MAGICKEYSRELAUNCH=1");
                if (!cancelled || result != 1602)
                    throw new InvalidOperationException("Expected cancellation after EXE replacement, MSI returned " + result);
            }
            finally
            {
                MsiSetExternalUIRecord(null, 0, IntPtr.Zero, out previous);
                GC.KeepAlive(progress);
            }
        }
        finally { MsiSetInternalUI(oldLevel, IntPtr.Zero); }
    }
}
