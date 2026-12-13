# Windows Installer integration test. This changes the machine, so run only in a clean hosted VM.
param([Parameter(Mandatory)][string]$PreviousMsi)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_REPOSITORY -ne 'rstrlnkv/MagicKeys' -or
    $env:GITHUB_EVENT_NAME -ne 'pull_request' -or ![Environment]::Is64BitProcess) {
    throw 'Only run this test in the GitHub-hosted Windows PR job.'
}

$installed = Join-Path $env:ProgramFiles 'MagicKeys\MagicKeys.exe'
$settings = Join-Path $env:APPDATA 'MagicKeys\settings.xml'
$bridge = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{9B20C836-3CA8-4B82-AB86-E2E2FBC4D99E}'
foreach ($path in @((Split-Path $installed), (Split-Path $settings), $bridge, 'HKLM:\SOFTWARE\MagicKeys')) {
    if (Test-Path -LiteralPath $path) { throw 'Expected a clean VM without MagicKeys.' }
}
$previousHash = 'A3A5654DEC434638F1ACA97560F564AFC4C196E888DD5190E42A897E96050C0C'
if ((Get-FileHash -LiteralPath $PreviousMsi).Hash -ne $previousHash) { throw 'Unexpected v0.2.4 MSI.' }
$exe = Get-Item -LiteralPath "$PSScriptRoot\..\MagicKeys.exe"
$version = $exe.VersionInfo.FileVersion
if ([version]$version -le [version]'0.2.4') { throw 'MSI upgrade requires a higher product version.' }
$candidate = Get-Item -LiteralPath "$PSScriptRoot\..\MagicKeys-$version-x64.msi"

function Install-TestPackage([string]$Path, [string]$Options) {
    $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -Wait -PassThru -WindowStyle Hidden -ArgumentList (
        '/i "{0}" /qn /norestart {1}' -f $Path, $Options)
    if ($process.ExitCode -ne 0) { throw "Windows Installer failed with $($process.ExitCode)." }
}

Install-TestPackage $PreviousMsi 'INSTALLSHORTCUT=0'
if ((Get-ItemProperty -LiteralPath $bridge).DisplayVersion -ne '0.2.4' -or
    (Get-FileHash -LiteralPath $installed).Hash -ne '55F3188C1CD920DA4BDAB57A42B0BBE8B23154EAF0E7627B7C3FF0FE9193871C') {
    throw 'Installed bridge differs from v0.2.4.'
}

# Let the old version serialize the test profile. Exit the child to release the EXE before upgrading.
powershell.exe -NoProfile -NonInteractive -Command {
    $ErrorActionPreference = 'Stop'
    $app = [Reflection.Assembly]::LoadFile("$env:ProgramFiles\MagicKeys\MagicKeys.exe")
    $profileData = [Activator]::CreateInstance($app.GetType('MagicKeys.Settings', $true))
    $profileData.UpdateChannel = 'dev'
    $profileData.MediaFirst = $false
    $profileData.FKeys[0] = 'key.delete'
    $profileData.Save()
}
if ($LASTEXITCODE) { throw 'The bridge could not create the test profile.' }
$before = (Get-FileHash -LiteralPath $settings).Hash
Write-Host 'Installed v0.2.4 and saved a custom F1 mapping and Dev subscription.'

# Verify rollback before retrying. A successful retry alone could hide a missing installation.
$oldHash = (Get-FileHash -LiteralPath $installed).Hash
Add-Type -Path "$PSScriptRoot\MsiRollbackTest.cs"
[MsiRollbackTest]::CancelAfterReplacement($candidate.FullName, $installed, $exe.FullName)
if (!(Test-Path -LiteralPath $bridge) -or !(Test-Path -LiteralPath $installed) -or
    (Get-ItemProperty -LiteralPath $bridge).DisplayVersion -ne '0.2.4' -or
    (Get-FileHash -LiteralPath $installed).Hash -ne $oldHash -or
    (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\MagicKeys').ShortcutChoice -ne '0' -or
    (Get-FileHash -LiteralPath $settings).Hash -ne $before) {
    throw 'MSI rollback did not restore the previous installation and settings after EXE replacement.'
}
Write-Host 'Cancelled after EXE replacement. The 0.2.4 registration, EXE, shortcut choice and settings were restored.'

Install-TestPackage $candidate.FullName ''
if ((Test-Path -LiteralPath $bridge) -or (Get-Item -LiteralPath $installed).VersionInfo.FileVersion -ne $version -or
    (Get-FileHash -LiteralPath $installed).Hash -ne (Get-FileHash -LiteralPath $exe.FullName).Hash) {
    throw 'Expected replacement of the bridge by the exact CI executable.'
}
if ((Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\MagicKeys').ShortcutChoice -ne '0' -or
    (Get-FileHash -LiteralPath $settings).Hash -ne $before) { throw 'Upgrade changed the user settings.' }

$app = [Reflection.Assembly]::LoadFile($installed)
$type = $app.GetType('MagicKeys.Settings', $true)
$reloaded = $type::Load()
if ($reloaded.UpdateChannel -ne 'dev' -or $reloaded.MediaFirst -or $reloaded.FKeys[0] -ne 'key.delete') {
    throw 'The upgraded application did not load the saved settings.'
}
Write-Host "MSI upgrade 0.2.4 -> $version passed. Settings, F1 mapping, subscription and shortcut choice retained."
