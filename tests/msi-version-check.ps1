# Test only the PowerShell version guard, never run the MSI build script.
$path = Join-Path $PSScriptRoot '..\installer\build-msi.cmd'
$guards = @(Get-Content -LiteralPath $path | Where-Object { $_ -like 'powershell -NoProfile -Command "if ($env:VERSION -cmatch *' })
if ($guards.Count -ne 1 -or $guards[0] -notmatch '^powershell -NoProfile -Command "(.*)"$') {
    throw 'Expected exactly one MSI version guard.'
}
$guard = $Matches[1]
$original = $env:VERSION
try {
    foreach ($case in @('0.2.3', '255.255.65535', '01.2.3', '256.0.0', '0.256.0', '0.0.65536')) {
        $env:VERSION = $case
        $expected = if ($case -in @('0.2.3', '255.255.65535')) { 0 } else { 1 }
        & powershell -NoProfile -Command $guard
        if ($LASTEXITCODE -ne $expected) { throw "Unexpected MSI validation result for ${case}: $LASTEXITCODE" }
    }
} finally {
    $env:VERSION = $original
}
'OK: MSI version guard (6 cases)'
