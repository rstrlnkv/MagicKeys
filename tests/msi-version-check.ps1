# Read the package definition and test the version guards without building the MSI.
$path = Join-Path $PSScriptRoot '..\installer\build-msi.cmd'
$wix = [xml](Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\installer\MagicKeys.wxs'))
$info = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\src\BuildInfo.cs')
if ($info -notmatch 'const string UpgradeCode = "([^"]+)"' -or
    $Matches[1] -ne $wix.Wix.Product.UpgradeCode -or $wix.Wix.Product.Version -cne '$(var.Version)') {
    throw 'MSI version or upgrade family differs from the app.'
}
$guards = @(Get-Content -LiteralPath $path | Where-Object { $_ -like 'powershell -NoProfile -Command "if ($env:VERSION -cmatch *' })
if ($guards.Count -ne 1 -or $guards[0] -notmatch '^powershell -NoProfile -Command "(.*)"$') {
    throw 'Expected exactly one MSI version guard.'
}
$guard = $Matches[1]
$fileChecks = @(Get-Content -LiteralPath $path | Where-Object { $_ -like 'powershell -NoProfile -Command *VersionInfo.FileVersion*' })
if ($fileChecks.Count -ne 1 -or $fileChecks[0] -notmatch '^powershell -NoProfile -Command "(.*)"$') {
    throw 'Expected exactly one EXE version guard.'
}
$fileCheck = $Matches[1]
$original = $env:VERSION
try {
    foreach ($case in @('0.2.3', '255.255.65535', '01.2.3', '256.0.0', '0.256.0', '0.0.65536', '0.2.4.1', '0.2.4-alpha.1', '0.2.4+5')) {
        $env:VERSION = $case
        $expected = if ($case -in @('0.2.3', '255.255.65535')) { 0 } else { 1 }
        & powershell -NoProfile -Command $guard
        if ($LASTEXITCODE -ne $expected) { throw "Unexpected MSI validation result for ${case}: $LASTEXITCODE" }
    }
    $env:VERSION = '0.2.4'
    foreach ($case in @('0.2.4', '0.2.4.0', '0.2.40', '0.2.4.1', '0.2.4-dev')) {
        $check = ($fileCheck -replace '\(Get-Item [^)]+\)\.VersionInfo\.FileVersion', "'$case'").Replace('%VERSION%', $env:VERSION)
        if ($check -ceq $fileCheck) { throw 'Could not isolate EXE check.' }
        & powershell -NoProfile -Command $check
        $expected = if ($case -in @('0.2.4', '0.2.4.0')) { 0 } else { 1 }
        if ($LASTEXITCODE -ne $expected) { throw "Unexpected EXE validation result for $case" }
    }
} finally {
    $env:VERSION = $original
}
'OK: MSI and EXE version guards (14 cases)'
# The final negative case correctly exits 1. Report the outcome of the whole suite.
exit 0
