# Read signed metadata without executing the application. Windows PowerShell 5.1.
param(
    [Parameter(Mandatory)][ValidateSet('MagicKeys','DIIISPL')][string]$Product,
    [Parameter(Mandatory)][string]$Plan,
    [Parameter(Mandatory)][string]$Payload
)
$ErrorActionPreference = 'Stop'
$successors = @{ MagicKeys = ''; DIIISPL = '' }
$successor = $successors[$Product]
$record = Get-Content -Raw -LiteralPath $Plan | ConvertFrom-Json
$exe = Join-Path $Payload "$Product.exe"
foreach ($path in @($exe, (Join-Path $Payload 'DIIISPL.ExplorerTAP.dll'))) {
    if ($path -ne $exe -and !($Product -eq 'DIIISPL' -and $record.channel -ceq 'DEV')) { continue }
    $signature = Get-AuthenticodeSignature -LiteralPath $path
    $matchesPin = $signature.SignerCertificate.Thumbprint -eq '103850469089DEECC19D0DD6CE1D4DD3307601FA'
    if ($successor) {
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $actual = [BitConverter]::ToString($sha.ComputeHash($signature.SignerCertificate.RawData)).Replace('-', '')
            $matchesPin = $successor -ceq $actual
        } finally { $sha.Dispose() }
    }
    if ($signature.Status -ne 'Valid' -or !$matchesPin) {
        throw 'Require the trusted product signer and successful Authenticode validation.'
    }
}
$assembly = [Reflection.Assembly]::ReflectionOnlyLoadFrom($exe)
$type = $assembly.GetType("$Product.BuildInfo", $true)
if ($assembly.GetName().Name -cne $Product -or $assembly.GetName().Version.ToString(3) -cne $record.version) {
    throw 'Wrong EXE or application version.'
}
$fields = @{
    Number = [string]$record.buildNumber
    DistributionId = $record.buildIdentifier
    DistributionChannel = $record.channel
    DistributionSource = $record.source
    DistributionRequest = $record.request
}
foreach ($name in $fields.Keys) {
    if ($type.GetField($name).GetRawConstantValue() -cne $fields[$name]) {
        throw "The signed EXE disagrees with the verified plan ($name)."
    }
}
