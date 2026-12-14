"""Generate isolated signature probes from pinned release source. Never execute a downloaded MSI."""
import argparse
import hashlib
from pathlib import Path
import re
import subprocess

PIN = "103850469089DEECC19D0DD6CE1D4DD3307601FA"
RELEASES = {
    "MagicKeys": [
        ("v0.3.1-alpha.1", "ca8769f82ff79ada7240025be6f72b8611ad1b1d",
         "9d8cc48d8e6a9757fcb6ff2d50ecf4f49ee951e8414801cfe4c0f42a8ad35b7a",
         "MagicKeys-0.3.1-x64.msi", "82ff3fee06dbb40a174aa66333d6d69dfe6d5f58a854f90e1f75b046fabeca60"),
    ],
    "DIIISPL": [
        ("v0.3.0", "64d094ecd293fd6f4c1d8791f81e32ad06d2b509",
         "29e4ad9f2e75c48817386d53723f4f6f8245d065ee77e3161ca00ddabd38b9a2",
         "DIIISPL-0.3.0-stable-x64.msi", "7ea28ece9af8131e3daa4d3a8e45a679459d509ac5380910b448c420ac90778e"),
        ("v0.4.1-dev.1", "1ac1ea753cacb26baa5a01f56e49609925bb1295",
         "8d84c8d37c433b84319d4bda4a69635f418e6614d504bbd3e23a494e605f5cfb",
         "DIIISPL-0.4.1-dev-x64.msi", "4ff62f6412bfe7bd95e2510ce15e3d8623a643ff0199915e8d128eb7a953f45a"),
    ],
}
NATIVE = {
    "MagicKeys": "7570edaf241865c20f544fcfa5e46b1128e7981f9452e008d6e1c18cc51fb295",
    "DIIISPL": "3ce563e8534466f9ea0b8c1ac17315d0cf418ca715c3feb792c810181737261a",
}


def source(commit, name, expected):
    data = subprocess.check_output(["git", "--no-replace-objects", "show", commit + ":src/" + name + ".cs"])
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError("Historical source hash mismatch")
    return data.decode("utf-8-sig")


def harness(product, code, fixture_pin):
    if not re.fullmatch("[0-9A-F]{40}", fixture_pin) or fixture_pin == PIN:
        raise ValueError("Distinct fixture identity required")
    start = code.index("private static string SignatureProblem(")
    end = code.index("private static void Forget(", start)
    methods = code[start:end]
    pin = 'private const string SignerThumbprint = "' + PIN + '";'
    if pin not in code or "private static int Verify(" not in methods:
        raise ValueError("Unexpected reader")
    extra = ""
    foreign = "Text.ForeignKey"
    if product == "MagicKeys":
        foreign = re.search(r'SignerThumbprint, StringComparison.OrdinalIgnoreCase\)\)\s+return ("[^"]+");', methods).group(1)
        extra = re.search(r"private const int CheckFailed = [^;]+;", code).group()
    # Only the error labels are substituted for the DIIISPL UI.
    template = """
    internal static class CLASSNAME {
        SIGNER
        EXTRA
        public static string Check(string path) { return SignatureProblem(path); }
        public static bool RefusesTrustedSuccessor(string path) {
            return Verify(path) == 0 && Check(path) == FOREIGN;
        }
        METHODS
    }
    """.replace("FOREIGN", foreign).replace("EXTRA", extra).replace("METHODS", methods)
    return """
using System;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
namespace PRODUCT {
    internal static class Text {
        public const string ErrNoRights="rights", ErrDriver="driver", ErrHardware="hardware",
                            ErrCombination="combination", ErrImpossible="impossible", ErrUnexplained="other";
        public const string TamperedFile="tampered", SignatureUnconfirmed="unsigned",
                            SignatureRejected="rejected", ForeignKey="foreign";
    }
    HISTORICAL
    SIMULATED
    internal static class Probe {
        public static int Main(string[] args) {
            if (args.Length != 5) return 1;
            // Real pinned MSI, test legacy MSI, same build with only a trusted successor signature.
            if (Published.Check(args[0]) != null) return 2;
            if (Published.Check(args[1]) == null || Published.Check(args[2]) == null) return 3;
            if (Fixture.Check(args[1]) != null) return 4;
            if (!Fixture.RefusesTrustedSuccessor(args[2]) || Fixture.Check(args[0]) == null) return 5;
            if (!DefaultReader.Accept(args[0]) || DefaultReader.Accept(args[2])) return 6;
            if (!Bridge.Accept(args[1]) || !Bridge.Accept(args[2])) return 7;
            if (OtherProduct.Accept(args[2]) || UntrustedReader.Accept(args[1])) return 8;
            if (!Bridge.Accept(args[3]) || OtherProduct.Accept(args[3])) return 9;
            if (Bridge.Accept(args[4])) return 10;
            return 0;
        }
    }
}
""".replace("PRODUCT", product).replace(
        "HISTORICAL", template.replace("CLASSNAME", "Published").replace("SIGNER", pin)
    ).replace("SIMULATED", template.replace("CLASSNAME", "Fixture").replace("SIGNER", pin.replace(PIN, fixture_pin)))


def rotation(product, legacy_pin, successor, untrusted):
    """Compile the real current methods in the empty, enrolled and wrong-product configurations."""
    if not all(re.fullmatch("[0-9A-F]{64}", pin) for pin in (successor, untrusted)) or successor == untrusted:
        raise ValueError("Distinct test signer hashes required")
    if not re.fullmatch("[0-9A-F]{40}", legacy_pin) or legacy_pin == PIN:
        raise ValueError("Expected disposable legacy identity")
    current = Path("src/Updater.cs").read_text(encoding="utf-8-sig")
    policy = Path("src/ReleasePolicy.cs").read_text(encoding="utf-8-sig")
    other = "DIIISPL" if product == "MagicKeys" else "MagicKeys"
    start = current.index("static string SignatureProblem(")
    methods = current[start:current.index("internal static void Forget(", start)]
    extra = ""
    if product == "MagicKeys":
        extra = re.search(r"private const int CheckFailed = [^;]+;", current).group()
    # Do not let a production pin or an external argument select the fixture policy.
    for name in (product, other):
        marker = name + 'Successor = ""'
        if policy.count(marker) != 1:
            raise ValueError("Review the enrollment fixture before activating a real pin")
    configured = policy.replace(product + 'Successor = ""', product + 'Successor = "' + successor + '"')
    wrong = policy.replace(product + 'Successor = ""', product + 'Successor = "' + untrusted + '"')
    def variant(source, namespace):
        return source.replace("namespace WindowsDelivery", "namespace " + namespace)
    def reader(name, ns, repo, pin):
        return ('internal static class ' + name + ' { const string Repo="' + repo +
                '"; const string SignerThumbprint="' + pin + '"; ' + extra +
                ' public static bool Accept(string path) { return SignatureProblem(path) == null; } ' +
                methods.replace("WindowsDelivery.", ns + ".") + '}')
    return (variant(configured, "Enrolled"),
            variant(wrong, "Untrusted"),
            'namespace ' + product + ' { using System; using System.Runtime.InteropServices; ' +
            'using System.Security.Cryptography.X509Certificates; ' +
            reader("DefaultReader", "WindowsDelivery", product, PIN) +
            reader("Bridge", "Enrolled", product, legacy_pin) +
            reader("OtherProduct", "Enrolled", other, legacy_pin) +
            reader("UntrustedReader", "Untrusted", product, PIN) + '}')


def generate(product, directory, fixture_pin, successor, untrusted):
    for tag, commit, sha, filename, checksum in RELEASES[product]:
        root = directory / tag
        root.mkdir()
        code = source(commit, "Updater", sha)
        native = source(commit, "Native", NATIVE[product])
        # Each policy variant needs its own compilation unit for its using directives.
        variants = rotation(product, fixture_pin, successor, untrusted)
        for unit_name, variant_source in zip(("Enrolled.cs", "Untrusted.cs", "Rotation.cs"), variants):
            (root / unit_name).write_text(variant_source, encoding="utf-8")
        (root / "Native.cs").write_text(native, encoding="utf-8")
        (root / "Probe.cs").write_text(harness(product, code, fixture_pin), encoding="utf-8")
        url = f"https://github.com/rstrlnkv/{product}/releases/download/{tag}/{filename}"
        artifact = root / filename
        subprocess.run(["curl.exe", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                        "--max-time", "90", "--max-filesize", "4194304", "-o", artifact, url], check=True)
        if hashlib.sha256(artifact.read_bytes()).hexdigest() != checksum:
            raise ValueError("Historical MSI hash mismatch")
        print(tag)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("product", choices=RELEASES)
    parser.add_argument("work", type=Path)
    parser.add_argument("pin")
    parser.add_argument("successor")
    parser.add_argument("untrusted")
    args = parser.parse_args()
    generate(args.product, args.work, args.pin, args.successor, args.untrusted)
