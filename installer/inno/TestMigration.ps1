# Disposable GitHub-hosted Windows job only. No application or production signing key is used.
param([Parameter(Mandatory)][ValidateSet('MagicKeys','DIIISPL')][string]$Product)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_EVENT_NAME -ne 'pull_request' -or
    $env:GITHUB_REPOSITORY -cne "rstrlnkv/$Product" -or ![Environment]::Is64BitProcess) {
    throw 'Only run in a disposable hosted PR job.'
}
$event = Get-Content -Raw -LiteralPath $env:GITHUB_EVENT_PATH | ConvertFrom-Json
if ($event.pull_request.head.repo.full_name -cne $env:GITHUB_REPOSITORY -or $env:GITHUB_HEAD_REF -cne 'work/installer-vm') { throw 'Unexpected source' }
$dir = Join-Path $env:ProgramFiles $Product
$installed = Join-Path $dir "$Product.exe"
$profileDir = Join-Path $env:APPDATA $Product
$profile = Join-Path $profileDir 'migration-sentinel.txt'
$key = "HKLM:\SOFTWARE\$Product"
$inno = "$key\Inno"
$arp = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$Product.Inno_is1"
$shortcut = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) "$Product.lnk"
$family = if ($Product -eq 'MagicKeys') { 'A32F9840-B221-44E1-85E5-02D76E790FA2' } else { '0E2BE8B0-FF5F-4590-9D0A-F7D9E6C6BDC1' }
# PowerShell can unwrap a COM string collection into a scalar or null.
# Only ERROR_NO_MORE_ITEMS denotes the end of a successful enumeration.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class MigrationProducts {
    [DllImport("msi.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint MsiEnumRelatedProductsW(string family, uint reserved, uint index, StringBuilder product);
    public static int Count(string family) {
        for (int i = 0; i < 2; i++) {
            var code = MsiEnumRelatedProductsW(family, 0, (uint)i, new StringBuilder(39));
            if (code == 259) return i;
            if (code != 0) throw new InvalidOperationException("MSI enumeration failed: " + code);
        }
        throw new InvalidOperationException("Duplicate MSI registrations");
    }
}
'@
function Count-Msi { return [MigrationProducts]::Count("{$family}") }
foreach ($path in @($dir,$profileDir,$key,$arp,$shortcut,"HKCU:\Software\$Product\Inno")) {
    if (Test-Path -LiteralPath $path) { throw "Expected a clean VM for $Product" }
}
if ((Count-Msi) -ne 0) { throw 'MSI already installed' }
$files = @(Get-ChildItem -LiteralPath $env:GITHUB_WORKSPACE -File -Filter "$Product-*.msi")
if ($files.Count -ne 1) { throw 'Expected one locally built MSI' }
$compiler = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Inno Setup 6\ISCC.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw 'Missing Inno Setup compiler' }
$work = Join-Path $env:RUNNER_TEMP ("migration-" + [guid]::NewGuid())
$payload = Join-Path $work 'input'
[void][IO.Directory]::CreateDirectory($payload)
$msi = Join-Path $work $files[0].Name
Copy-Item -LiteralPath $files[0].FullName -Destination $msi
if ((Get-AuthenticodeSignature $msi).Status -ne 'NotSigned') { throw 'Expected unsigned CI input' }
$exe = Join-Path $payload "$Product.exe"
$source = @"
[assembly: System.Reflection.AssemblyVersion("0.9.0.0")]
namespace $Product {
    public static class BuildInfo {
        public const string Number="999", DistributionId="009A999", DistributionChannel="STABLE";
        public const string DistributionSource="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", DistributionRequest="bid1-1-vm";
        public static void Main() {}
    }
}
"@
$src = Join-Path $work 'Fixture.cs'
[IO.File]::WriteAllText($src,$source)
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe "/out:$exe" $src
if ($LASTEXITCODE -ne 0) { throw 'Fixture compilation failed' }
foreach ($file in 'README.md','LICENSE.txt') { [IO.File]::WriteAllText("$payload\$file",'Fixture') }
if ($Product -eq 'MagicKeys') {
    [void][IO.Directory]::CreateDirectory("$payload\layouts")
    [IO.File]::WriteAllText("$payload\layouts\sample.xml",'<sample/>')
} else { [IO.File]::WriteAllText("$payload\MANUAL.md",'Fixture') }

function Assert-Signed([string]$path) {
    $s = Get-AuthenticodeSignature -LiteralPath $path
    if ($s.Status -ne 'Valid' -or $s.SignerCertificate.Thumbprint -ne $cert.Thumbprint) {
        throw "Rejected test signature on $path ($($s.Status))"
    }
}
function Sign-Fixture([string]$path) {
    if (![IO.Path]::GetFullPath($path).StartsWith("$work\",[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Only temporary fixtures can be signed'
    }
    [void](Set-AuthenticodeSignature -LiteralPath $path -Certificate $cert -HashAlgorithm SHA256)
}
function Run-Checked([string]$path, [string]$options, [int]$expected = 0) {
    $job = Start-Process -FilePath $path -ArgumentList $options -Wait -PassThru
    if ($job.ExitCode -ne $expected) { throw "$path returned $($job.ExitCode), expected $expected" }
}
function Check-Profile {
    if ((Get-FileHash -LiteralPath $profile).Hash -ne $profileHash) { throw 'Profile changed' }
}
function Invoke-Msi([string]$mode) {
    Assert-Signed $msi
    if ((Get-FileHash $msi).Hash -ne $msiHash) { throw 'MSI changed' }
    Run-Checked "$env:SystemRoot\System32\msiexec.exe" ('/{0} "{1}" /qn /norestart INSTALLSHORTCUT=0' -f $mode,$msi)
    Check-Profile
    if ($mode -eq 'i') {
        if ((Count-Msi) -ne 1 -or !(Test-Path $installed) -or (Test-Path $arp) -or (Test-Path $shortcut)) {
            throw 'Unexpected legacy installation'
        }
    } elseif ((Count-Msi) -ne 0 -or (Test-Path $dir) -or (Test-Path $arp)) { throw 'MSI removal incomplete' }
}
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject ("CN=Disposable VM " + [guid]::NewGuid()) -KeyExportPolicy NonExportable -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddHours(2)
$trust = New-Object System.Security.Cryptography.X509Certificates.X509Store('Root','LocalMachine')
try {
    Sign-Fixture $exe
    $before = Get-AuthenticodeSignature -LiteralPath $exe
    if ($before.Status -eq 'Valid' -or $before.SignerCertificate.Thumbprint -ne $cert.Thumbprint) {
        throw 'Expected a matching test signer without system trust'
    }
    $plan = Join-Path $work 'plan.json'
    @{project=$Product.ToLowerInvariant(); family=$family; platformCheck='msi'; source=('a'*40);
      version='0.9.0'; sourceVersion='0.9.0'; channel='STABLE'; stage='RC'; status='reserved';
      buildNumber=999; gitCount=1; highWater=999; iteration=1; revision=0; request='bid1-1-vm';
      buildIdentifier='009A999'} | ConvertTo-Json | Set-Content -Encoding ASCII -LiteralPath $plan
    $verify = Join-Path $PSScriptRoot 'VerifyPayload.ps1'
    $testVerify = Join-Path $work 'VerifyFixture.ps1'
    $policy = [IO.File]::ReadAllText($verify)
    $pin = '103850469089DEECC19D0DD6CE1D4DD3307601FA'
    if (!$policy.Contains($pin)) { throw 'Unexpected signer policy' }
    [IO.File]::WriteAllText($testVerify,$policy.Replace($pin,$cert.Thumbprint))
    $rejected = $false
    try { & $testVerify -Product $Product -Plan $plan -Payload $payload }
    catch { if ($_.Exception.Message -notlike '*trusted product signer*') { throw }; $rejected = $true }
    if (!$rejected) { throw 'Matching signer without trust passed the verifier' }
    $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new($cert.RawData)
    $trust.Open('ReadWrite')
    $trust.Add($public)
    Assert-Signed $exe
    Sign-Fixture $msi
    Assert-Signed $msi
    $msiHash = (Get-FileHash $msi).Hash
    # The production verifier must reject the trusted but unrelated test signer.
    $rejected = $false
    try { & $verify -Product $Product -Plan $plan -Payload $payload }
    catch { if ($_.Exception.Message -notlike '*trusted product signer*') { throw }; $rejected = $true }
    if (!$rejected) { throw 'Production pin accepted a fixture' }
    & $testVerify -Product $Product -Plan $plan -Payload $payload
    Write-Host 'PASS matching signer alone is insufficient; trusted wrong signer rejected; trusted test identity verified'
    Push-Location $PSScriptRoot
    try {
        $generator = @'
import candidate as c, sys
from pathlib import Path
product, work = sys.argv[1], Path(sys.argv[2])
plan = c.load_json((work/'plan.json').read_text())
source = work/'input'
hashes = {p.relative_to(source).as_posix(): c.digest(p) for p in source.rglob('*') if p.is_file()}
c.stage(product,plan,source,hashes,work/'out')
c.render(product,plan,work/'out')
'@
        $generator | python -B - $Product $work
        if ($LASTEXITCODE -ne 0) { throw 'Staging failed' }
    } finally { Pop-Location }
    & $compiler /Q "$work\out\Setup.iss"
    if ($LASTEXITCODE -ne 0) { throw 'ISCC failed' }
    $setup = "$work\out\$Product-0.9.0-009A999-candidate.exe"
    Sign-Fixture $setup
    Assert-Signed $setup
    $opts = '/ALLUSERS /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /TASKS=""'
    [void][IO.Directory]::CreateDirectory($profileDir)
    [IO.File]::WriteAllText($profile, [guid]::NewGuid().ToString())
    $profileHash = (Get-FileHash $profile).Hash
    # The default directory must be absent here. Only MSI ownership should block Setup.
    $custom = Join-Path $env:ProgramFiles ("Migration-" + [guid]::NewGuid())
    $customExe = Join-Path $custom "$Product.exe"
    Assert-Signed $msi
    Run-Checked "$env:SystemRoot\System32\msiexec.exe" ('/i "{0}" /qn /norestart INSTALLSHORTCUT=0 INSTALLFOLDER="{1}"' -f $msi,$custom)
    if ((Count-Msi) -ne 1 -or (Test-Path $dir) -or !(Test-Path $customExe)) { throw 'Unexpected custom MSI state' }
    $customHash = (Get-FileHash $customExe).Hash
    Run-Checked $setup $opts 7
    if ((Count-Msi) -ne 1 -or (Test-Path $dir) -or (Test-Path $arp) -or (Get-FileHash $customExe).Hash -ne $customHash) {
        throw 'Setup changed the custom MSI installation'
    }
    Invoke-Msi 'x'
    if (Test-Path $customExe) { throw 'Custom MSI uninstall failed' }
    Write-Host 'PASS custom MSI ownership blocked Setup with empty default path'
    Invoke-Msi 'i'
    $legacy = (Get-FileHash $installed).Hash
    Run-Checked $setup $opts 7
    if ((Count-Msi) -ne 1 -or (Test-Path $arp) -or (Get-FileHash $installed).Hash -ne $legacy) { throw 'Setup crossed MSI ownership' }
    Write-Host 'PASS Setup refused while MSI owned the installation'
    Invoke-Msi 'x'
    # Simulate interruption after detachment by restoring from the retained MSI.
    Invoke-Msi 'i'
    if ((Get-FileHash $installed).Hash -ne $legacy) { throw 'Restored bytes differ' }
    Write-Host 'PASS restored MSI registration, payload and profile after detachment'
    Invoke-Msi 'x'
    Assert-Signed $setup
    Run-Checked $setup $opts
    Check-Profile
    Assert-Signed $installed
    $state = Get-ItemProperty $inno
    if ((Count-Msi) -ne 0 -or !(Test-Path $arp) -or (Test-Path $shortcut) -or
        $state.InstallDir -ne $dir -or $state.Build -ne '999' -or $state.Phase -ne 'STABLE' -or
        (Get-FileHash $installed).Hash -ne (Get-FileHash $exe).Hash) { throw 'Setup readback mismatch' }
    Run-Checked "$dir\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
    Check-Profile
    if ((Test-Path $arp) -or (Test-Path $inno) -or (Test-Path $installed) -or (Count-Msi) -ne 0) { throw 'Uninstall incomplete' }
    Write-Host 'PASS machine-wide Setup, shortcut opt-out, single owner, retained profile and uninstall'
} finally {
    try { if ($public) { $trust.Remove($public) } } finally {
        $trust.Close()
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\" + $cert.Thumbprint) -DeleteKey
    }
}
exit 0
