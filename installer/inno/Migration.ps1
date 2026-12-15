# SPDX-License-Identifier: GPL-3.0-or-later
# Disposable lab only. The caller authenticates the manifest independently.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('MagicKeys','DIIISPL')][string]$Product,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$Attempt,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}$')][string]$ManifestHash,
    [Parameter(Mandatory)][ValidateSet('Start','Resume','Supervise')][string]$Action,
    [string]$Bundle,
    [switch]$Consent,
    [switch]$Automatic
)
$ErrorActionPreference = 'Stop'
if ($Attempt -cnotmatch '\A[0-9a-f]{32}\z' -or $ManifestHash -notmatch '\A[0-9a-f]{64}\z') {
    throw 'Invalid recovery identity'
}
$ManifestHash = $ManifestHash.ToUpperInvariant()
Set-StrictMode -Version Latest
$hosted = $env:GITHUB_ACTIONS -ceq 'true' -and $env:RUNNER_ENVIRONMENT -ceq 'github-hosted' -and $env:RUNNER_OS -ceq 'Windows'
if ((!$hosted -and !$Automatic) -or ($Automatic -and $Action -ne 'Resume') -or
    ![Environment]::Is64BitProcess -or
    !([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Hosted migration or authorized sign-in recovery required' }
if ($Action -ne 'Resume' -and (!$Consent -or !$Bundle)) { throw 'Explicit consent and verified bundle required' }

$root = [Environment]::GetFolderPath('ProgramFiles')
$app = Join-Path $root $Product
$exe = Join-Path $app "$Product.exe"
$homeDir = Join-Path $root "$Product.Migration"
$txn = Join-Path $homeDir $Attempt
$cache = Join-Path $txn 'bridge.msi'
$setup = Join-Path $txn 'setup.exe'
$marker = Join-Path $app '.migration-id'
$journal = Join-Path $txn 'state.json'
$partial = Join-Path $txn 'partial'
$prepared = Join-Path $txn 'prepared'
$settings = Join-Path ([Environment]::GetFolderPath('ApplicationData')) $Product
$link = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) "$Product.lnk"
$family = if ($Product -eq 'MagicKeys') { '{A32F9840-B221-44E1-85E5-02D76E790FA2}' } else { '{0E2BE8B0-FF5F-4590-9D0A-F7D9E6C6BDC1}' }
$key = "Software\$Product"
$arp = "Software\Microsoft\Windows\CurrentVersion\Uninstall\$Product.Inno_is1"
$msiexec = Join-Path ([Environment]::SystemDirectory) 'msiexec.exe'
$autoImage = Join-Path $txn 'Recover.exe'
$autoScript = Join-Path $txn 'Migration.ps1'
$pending = Join-Path $txn 'auto.pending'
$once = 'Software\Microsoft\Windows\CurrentVersion\RunOnce'
$value = "$Product.Migration.$Attempt"
$command = '"{0}" --recover-migration {1} {2}' -f $autoImage,$Attempt,$ManifestHash
$identity = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$binding = "$identity|$Attempt|$ManifestHash"
if ($Automatic) {
    # Only the protected updater copy can resume outside the original job.
    if ($PSCommandPath -ine $autoScript) { throw 'Unexpected recovery location' }
    foreach ($item in $homeDir,$txn,$autoImage,$autoScript,$pending) {
        if ((Get-Item -Force -LiteralPath $item).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked recovery path' }
    }
    $parentId = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
    if ((Get-Process -Id $parentId).Path -ine $autoImage -or [IO.File]::ReadAllText($pending) -cne $binding) {
        throw 'Unexpected recovery process or account'
    }
}

# Never replay Start. A new process reconciles actual installation state.
if ($Action -eq 'Supervise') {
    if (Test-Path $txn) { throw 'Attempt already exists' }
    $arguments = @('-NoProfile','-NonInteractive','-File',$PSCommandPath,
                   '-Product',$Product,'-Attempt',$Attempt,'-ManifestHash',$ManifestHash)
    & "$PSHOME\powershell.exe" @arguments -Action Start -Bundle $Bundle -Consent
    $code = $LASTEXITCODE
    if ($code -in 0,10) { exit $code }
    if (!(Test-Path $journal)) { throw 'No committed transaction' }
    Write-Host 'TRACE supervisor starting recovery'
    & "$PSHOME\powershell.exe" @arguments -Action Resume
    if ($LASTEXITCODE -ne 0) { throw 'Supervised recovery blocked' }
    $final = (Get-Content -LiteralPath $journal -Raw | ConvertFrom-Json).phase
    if ($final -eq 'restored') { exit 10 }
    if ($final -ne 'complete') { throw 'Unresolved migration' }
    exit 0
}

$installer = New-Object -ComObject WindowsInstaller.Installer

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class MigrationOwner {
    [DllImport("msi.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint MsiEnumRelatedProductsW(string family, uint reserved, uint index, StringBuilder product);
    [DllImport("advapi32.dll", ExactSpelling=true)]
    private static extern int RegFlushKey(Microsoft.Win32.SafeHandles.SafeRegistryHandle key);

    public static void FlushRegistration() {
        using (var machine = Microsoft.Win32.RegistryKey.OpenBaseKey(
                Microsoft.Win32.RegistryHive.LocalMachine, Microsoft.Win32.RegistryView.Registry64))
        using (var software = machine.OpenSubKey("SOFTWARE")) {
            int result = RegFlushKey(software.Handle);
            if (result != 0) throw new System.ComponentModel.Win32Exception(result);
        }
    }

    public static string Find(string family) {
        string product = null;
        for (int i = 0; i < 2; i++) {
            var codeBuffer = new StringBuilder(39);
            var code = MsiEnumRelatedProductsW(family, 0, (uint)i, codeBuffer);
            if (code == 259) return product;
            if (code == 0) product = codeBuffer.ToString();
            if (code != 0) throw new InvalidOperationException("MSI enumeration failed: " + code);
        }
        throw new InvalidOperationException("Duplicate MSI registrations");
    }
}
'@

function Assert-Plain([string]$Path) {
    if ((Get-Item -Force -LiteralPath $Path).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked path blocked' }
}
function Get-Digest([string]$Path) {
    Assert-Plain $Path
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
function Get-Inventory([string]$Path, [string]$Prefix = '') {
    Assert-Plain $Path
    foreach ($entry in @(Get-ChildItem -Force -LiteralPath $Path | Sort-Object Name)) {
        Assert-Plain $entry.FullName
        $name = $Prefix + $entry.Name
        if ($entry.PSIsContainer) {
            "$name/"
            Get-Inventory $entry.FullName "$name/"
        } else { "$name|$(Get-Digest $entry.FullName)" }
    }
}
function Get-TreeHash([string]$Path) {
    $items = @(Get-Inventory $Path)
    if (!$items.Count) { throw 'Missing inventory' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($items -join [char]10)))).Replace('-','') }
    finally { $sha.Dispose() }
}
function Assert-Package($Path,$Hash,$Pin) {
    if ((Get-Digest $Path) -ne $Hash) { throw 'Recovery package digest mismatch' }
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Thumbprint -ne $Pin) { throw 'Unexpected signer' }
}
function Get-Owner([switch]$InspectRepair) {
    if (Get-Process -Name $Product -ErrorAction SilentlyContinue) { throw 'Close the application first' }
    if ($Product -eq 'DIIISPL' -and (Get-Process -Name explorer -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Modules } | Where-Object { $_.ModuleName -eq 'DIIISPL.ExplorerTAP.dll' })) { throw 'Loaded integration' }
    if ((Test-Path "HKCU:\$key\Inno") -or (Test-Path "HKCU:\$arp")) { throw 'Conflicting user registration' }
    if (Test-Path $app) { Assert-Plain $app }
    $ids = @([MigrationOwner]::Find($family) | Where-Object { $_ })
    $registration = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($key)
    $folder = $null
    if ($registration) {
        try { $folder = $registration.GetValue('InstallFolder',$null) }
        finally { $registration.Dispose() }
    }
    if ($null -ne $folder -and ($folder -isnot [string] -or !$folder)) { throw 'Malformed installation folder' }
    $inno = Test-Path "HKLM:\$key\Inno"
    if ($inno -ne (Test-Path "HKLM:\$arp") -or $ids.Count -gt 1 -or
        ($inno -and ($ids.Count -or $folder)) -or ([bool]$folder -ne ($ids.Count -eq 1))) { throw 'Ambiguous registration' }
    if ($ids.Count) {
        if ($folder.TrimEnd('\') -ne $app -or $installer.ProductInfo($ids[0],'VersionString') -ne $plan.version -or
            $ids[0] -ne $plan.productCode) { throw 'Unexpected MSI owner' }
        # A registration can survive a hard reset even though the bridge files
        # are gone. Never classify that as a healthy install or a foreign MSI.
        if ($InspectRepair -and !(Test-Path $app)) { return 'registered-only' }
        if ($InspectRepair -and (Test-Path $marker)) { return 'mixed' }
        if (!(Test-Path $exe -PathType Leaf) -or (Get-Digest $exe) -ne $plan.oldExe) {
            throw 'Unexpected MSI owner'
        }
        return 'bridge'
    }
    if ($inno) {
        $state = Get-ItemProperty "HKLM:\$key\Inno"
        if ($state.InstallDir -ne $app -or $state.Build -ne $plan.number -or $state.Version -ne $plan.version -or
            $state.Phase -cne $plan.channel) { throw 'Unexpected Inno owner' }
        return 'inno'
    }
    return 'none'
}
function Get-Shortcut {
    if (!(Test-Path $link)) { return $false }
    Assert-Plain $link
    if ((New-Object -ComObject WScript.Shell).CreateShortcut($link).TargetPath -ne $exe) { throw 'Unrelated shortcut' }
    return $true
}
function Arm-Updater {
    Assert-Package $exe $plan.oldExe $plan.legacy
    [IO.File]::Copy($exe,$autoImage,$false)
    [IO.File]::Copy($PSCommandPath,$autoScript,$false)
    Assert-Plain $autoImage
    Assert-Plain $autoScript
    $locked = [IO.File]::OpenRead($autoImage)
    try {
        Assert-Package $autoImage $plan.oldExe $plan.legacy
        $proc = Start-Process -FilePath $autoImage -ArgumentList "--arm-migration $Attempt $ManifestHash" -Wait -PassThru
        if ($proc.ExitCode -ne 0) { throw "Updater registration failed $($proc.ExitCode)" }
    } finally { $locked.Dispose() }
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($once)
    try {
        if (!$k -or $k.GetValue($value) -cne $command -or [IO.File]::ReadAllText($pending) -cne $binding) {
            throw 'Missing one-shot updater entry'
        }
    } finally { if ($k) { $k.Dispose() } }
    Write-Host 'TRACE updater armed for sign-in'
}
function Disarm-Updater {
    $k = if (!$Automatic) { [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($once,$true) }
    if ($k) {
        try {
            if ($k.GetValue($value) -ceq $command) {
                $k.DeleteValue($value,$false)
                $k.Flush()
            }
        } finally { $k.Dispose() }
    }
    if (Test-Path -LiteralPath $pending) {
        Assert-Plain $pending
        if ([IO.File]::ReadAllText($pending) -ceq $binding) { [IO.File]::Delete($pending) }
    }
}
function Save-State([string]$Phase) {
    $record = @{attempt=$Attempt; manifest=$ManifestHash; phase=$Phase; shortcut=$shortcut; settings=$profileHash; bridgeTree=$bridgeTree}
    $temp = Join-Path $txn ([guid]::NewGuid().ToString('N'))
    $stream = [IO.File]::Open($temp,'CreateNew','Write','None')
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Compress))
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
    } finally { $stream.Dispose() }
    if (Test-Path $journal) { [IO.File]::Replace($temp,$journal,"$temp.previous") }
    else { [IO.File]::Move($temp,$journal) }
    if ($Phase -in 'complete','restored') { Disarm-Updater }
    Write-Host "TRACE migration $Product $Phase"
}
function Assert-Settings {
    if ((Get-TreeHash $settings) -ne $profileHash) { throw 'Settings changed' }
}
function Assert-Installed([string]$Kind) {
    if ((Get-Owner) -ne $Kind -or (Get-Shortcut) -ne $shortcut) { throw 'Owner or shortcut mismatch' }
    Assert-Settings
    if ($Kind -eq 'bridge' -and (Get-TreeHash $app) -ne $bridgeTree) { throw 'Bridge inventory mismatch' }
    if ($Kind -eq 'inno') {
        foreach ($file in 'unins000.exe','unins000.dat') {
            $uninstall = Join-Path $app $file
            Assert-Plain $uninstall
            if ((Get-Item $uninstall).Length -le 0) { throw 'Incomplete Inno uninstaller' }
        }
        foreach ($item in $plan.files) {
            if ((Get-Digest (Join-Path $app $item.name)) -ne $item.hash) { throw 'Payload mismatch' }
        }
    }
}
function Assert-Partial([string]$Path,[switch]$Quarantine) {
    Assert-Plain $Path
    $proof = Join-Path $Path '.migration-id'
    Assert-Plain $proof
    if ([IO.File]::ReadAllText($proof) -cne $Attempt) { throw 'Foreign partial installation' }
    $allowed = @('.migration-id|' + (Get-Digest $proof))
    foreach ($item in $plan.files) { $allowed += "$($item.name)|$($item.hash)" }
    if ($Product -eq 'MagicKeys') { $allowed += 'layouts/' }
    $entries = @(Get-Inventory $Path)
    # NTFS may persist the allocated length before any file data. Quarantine
    # only a completely blank image of the authenticated length at the first
    # copy boundary. Never count this file as installed or run it.
    if ($Quarantine -and !($entries -cmatch '^README\.md\|') -and
        !($entries -cmatch '^(MANUAL\.md|LICENSE\.txt|layouts/)')) {
        $target = $plan.files | Where-Object { $_.name -ceq "$Product.exe" }
        $image = Join-Path $Path "$Product.exe"
        if ($target.PSObject.Properties['size'] -and ($target.size -is [int] -or $target.size -is [long]) -and
            $target.size -gt 0 -and $target.size -le 64MB -and (Test-Path -LiteralPath $image -PathType Leaf) -and
            (Get-Item -LiteralPath $image).Length -eq $target.size) {
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $blank = [BitConverter]::ToString($sha.ComputeHash([byte[]]::new([int]$target.size))).Replace('-','') }
            finally { $sha.Dispose() }
            $zeroEntry = "$Product.exe|$blank"
            if ($zeroEntry -cin $entries) {
                $allowed += $zeroEntry
                Write-Host 'TRACE preserving blank first-copy image in quarantine'
            }
        }
    }
    foreach ($line in $entries) {
        if ($line -cnotin $allowed -and $line -cnotmatch '^unins000\.(dat|exe|msg)\|[0-9A-F]{64}$') { throw 'Unexpected partial file' }
    }
}
function Sync-Transaction {
    # Persist the renamed journal and cached media, not just the temporary file.
    $drive = [IO.Path]::GetPathRoot($txn)
    if ($drive -notmatch '^[A-Za-z]:\\$') { throw 'Local transaction volume required' }
    Write-VolumeCache -DriveLetter $drive[0] -ErrorAction Stop
}
function Invoke-Bridge([ValidateSet('x','i')][string]$Mode) {
    Assert-Settings
    Assert-Package $cache $plan.msi $plan.legacy
    $argsMsi = '/{0} "{1}" /qn /norestart SHORTCUTCHOSEN=1 INSTALLSHORTCUT={2}' -f $Mode,$cache,[int]$shortcut
    $job = Start-Process $msiexec -ArgumentList $argsMsi -Wait -PassThru
    if ($job.ExitCode -ne 0) { throw "Windows Installer returned $($job.ExitCode)" }
}
function Resolve-Transaction([string]$Phase) {
    Assert-Settings
    $recoverable = $Phase -in 'installing','failed','restoring'
    $owner = Get-Owner -InspectRepair:$recoverable
    if ($owner -eq 'inno' -and $Phase -eq 'failed') { throw 'Registration present after failed Setup' }
    if ($owner -eq 'inno' -and $Phase -eq 'installing') {
        Assert-Installed inno
        if (Test-Path $marker) {
            Assert-Plain $marker
            if ([IO.File]::ReadAllText($marker) -cne $Attempt) { throw 'Wrong transaction marker' }
            [IO.File]::Delete($marker)
        }
        Save-State 'complete'
        return
    }
    if ($owner -eq 'bridge') {
        Assert-Installed bridge
        Save-State 'restored'
        return
    }
    if ($owner -notin 'mixed','registered-only','none') { throw 'Unsafe rollback state' }
    if ((Get-Shortcut) -and (!$shortcut -or $owner -eq 'none')) { throw 'Unexpected shortcut' }
    Assert-Package $cache $plan.msi $plan.legacy
    $canQuarantine = $owner -eq 'none' -and $recoverable
    if (Test-Path $app) {
        if ($Phase -notin 'installing','failed' -or (Test-Path $partial)) { throw 'Unowned installation directory' }
        Assert-Partial $app -Quarantine:$canQuarantine
        [IO.Directory]::Move($app,$partial)
    }
    # Revalidate quarantined bytes even when resuming after the move. A
    # missing application directory alone never authorizes registered repair.
    if (Test-Path $partial) { Assert-Partial $partial -Quarantine:$canQuarantine }
    elseif ($owner -eq 'registered-only') {
        # A rolled back directory rename can leave the flushed ticket in place.
        Assert-Partial $prepared
        if (@(Get-ChildItem -LiteralPath $prepared -Force).Count -ne 1) { throw 'Invalid prepared directory' }
    } elseif ($owner -ne 'none') { throw 'No transaction-bound partial installation' }
    # Only the verified, elevated MSI repair can request one further sign-in.
    # The original entry has already been consumed. Never renew a retry.
    if ($Automatic -and !(Test-Path -LiteralPath "$txn\auto.retry")) {
        Assert-Plain "$txn\auto.started"
        $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($once)
        try {
            if ($null -ne $k.GetValue($value) -or $null -ne $k.GetValue("$value.Retry")) {
                throw 'Sign-in entry conflict'
            }
            $k.SetValue("$value.Retry",$command,[Microsoft.Win32.RegistryValueKind]::String)
            $script:retryArmed = $true
            $k.Flush()
            if ($k.GetValue("$value.Retry") -cne $command) { throw 'Retry registration failed' }
        } finally { $k.Dispose() }
    }
    Save-State 'restoring'
    Sync-Transaction
    $current = Get-Owner -InspectRepair
    if (Test-Path $app) { throw 'Directory changed before recovery' }
    if ($owner -in 'mixed','registered-only' -and $current -eq 'registered-only') {
        # The cached MSI is already verified and locked. Repeat its normal
        # detach/install sequence rather than relying on a damaged source list.
        if (Test-Path $partial) { Assert-Partial $partial } else { Assert-Partial $prepared }
        Write-Host 'TRACE repairing registered bridge'
        Invoke-Bridge x
        [MigrationOwner]::FlushRegistration()
        Sync-Transaction
    } elseif ($owner -ne 'none' -or $current -ne 'none') { throw 'Owner changed before recovery' }
    if ((Get-Owner) -ne 'none' -or (Test-Path $app) -or (Get-Shortcut)) { throw 'MSI not detached for recovery' }
    Invoke-Bridge i
    Assert-Installed bridge
    Save-State 'restored'
}

function Assert-Idle {
    # The controller might have been interrupted while the installer kept running.
    $busy = @(Get-CimInstance Win32_Process | Where-Object {
        $_.ProcessId -ne $PID -and ($_.Name -in 'setup.exe','setup.tmp','unins000.exe' -or
        ($_.Name -eq 'msiexec.exe' -and $_.CommandLine -match 'bridge\.msi') -or
        ($_.Name -like '*.tmp' -and $_.CommandLine -like "*$Attempt*"))
    })
    if ($busy.Count) { throw 'Another installation is active' }
}
function Assert-Manifest {
    if ($plan.product -cne $Product -or $plan.attempt -cne $Attempt -or $plan.family -ne $family -or
        $plan.channel -cne $(if ($Product -eq 'MagicKeys') { 'DEV' } else { 'STABLE' }) -or
        $plan.version -notmatch '^\d+\.\d+\.\d+$' -or $plan.bridgeNumber -le 0 -or
        [long]$plan.number -le [long]$plan.bridgeNumber -or $plan.legacy -eq $plan.successor) { throw 'Incompatible migration plan' }
    $required = @("$Product.exe",'README.md','LICENSE.txt')
    if ($Product -eq 'DIIISPL') { $required += 'MANUAL.md' }
    $names = @()
    foreach ($item in $plan.files) {
        $layout = $Product -eq 'MagicKeys' -and $item.name -cmatch '^layouts/[A-Za-z0-9_-]+\.xml$' -and
            $item.name -notmatch '^layouts/(AUX|PRN|NUL|CON|COM[1-9]|LPT[1-9])\.xml$'
        if ((!$layout -and $item.name -cnotin $required) -or
            $item.hash -notmatch '^[A-F0-9]{64}$' -or $item.name -in $names) { throw 'Invalid payload index' }
        $names += $item.name
    }
    if ($Product -eq 'MagicKeys' -and !($names -match '^layouts/')) { throw 'Missing layouts' }
    foreach ($name in $required) {
        if ($name -cnotin $names) { throw 'Incomplete payload' }
    }
}
function Assert-Database {
    $db = $installer.OpenDatabase($cache,0)
    try {
        $expected = @{ProductCode=$plan.productCode; UpgradeCode=$family; ProductVersion=$plan.version; ProductName=$Product}
        foreach ($field in $expected.Keys) {
            $view = $db.OpenView("SELECT Value FROM Property WHERE Property = '$field'")
            try {
                $view.Execute()
                if ($view.Fetch().StringData(1) -ne $expected[$field]) { throw "Bridge mismatch $field" }
            } finally { $view.Close() }
        }
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($db) }
}

[void][IO.Directory]::CreateDirectory($homeDir)
Assert-Plain $homeDir
$gate = [IO.File]::Open("$homeDir\lock",'OpenOrCreate','ReadWrite','None')
$retryArmed = $false
$locks = @()
try {
    Assert-Idle
    if ($Action -eq 'Start') {
        if (Test-Path $txn) { throw 'Attempt already exists' }
        foreach ($prior in (Get-ChildItem -LiteralPath $homeDir -Directory -Force)) {
            Assert-Plain $prior.FullName
            $previous = Join-Path $prior.FullName 'state.json'
            if ((Test-Path $previous) -and (Get-Content $previous -Raw | ConvertFrom-Json).phase -notin 'complete','restored') {
                throw 'Unfinished migration requires recovery'
            }
        }
        [void][IO.Directory]::CreateDirectory($txn)
        foreach ($file in 'manifest.json','bridge.msi','setup.exe') {
            $src = Join-Path $Bundle $file
            Assert-Plain $src
            [IO.File]::Copy($src,(Join-Path $txn $file),$false)
        }
    }
    Assert-Plain $txn
    $manifest = Join-Path $txn 'manifest.json'
    foreach ($file in $manifest,$cache) {
        Assert-Plain $file
        $locks += [IO.File]::OpenRead($file)
    }
    if ((Get-Digest $manifest) -ne $ManifestHash) { throw 'Manifest digest mismatch' }
    $plan = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    Assert-Manifest
    if ($Automatic) { Assert-Package $autoImage $plan.oldExe $plan.legacy }
    Assert-Package $cache $plan.msi $plan.legacy
    Assert-Database
    if ($Action -eq 'Resume') {
        Assert-Plain $journal
        $saved = Get-Content -LiteralPath $journal -Raw | ConvertFrom-Json
        if ($saved.attempt -cne $Attempt -or $saved.manifest -ne $ManifestHash -or $saved.shortcut -isnot [bool] -or
            $saved.phase -cnotin 'detaching','installing','failed','restoring','complete','restored') { throw 'Invalid journal' }
        $shortcut = $saved.shortcut
        $profileHash = $saved.settings
        $bridgeTree = $saved.bridgeTree
        if ($bridgeTree -notmatch '\A[0-9a-f]{64}\z') { throw 'Invalid bridge inventory' }
        if ($saved.phase -in 'complete','restored') {
            if ($saved.phase -eq 'complete') { Assert-Installed inno } else { Assert-Installed bridge }
            Disarm-Updater
            Write-Host "TRACE already $($saved.phase)"
            return
        }
        Resolve-Transaction $saved.phase
        return
    }
    Assert-Plain $setup
    $locks += [IO.File]::OpenRead($setup)
    Assert-Package $setup $plan.setup $plan.successor
    if ((Get-Owner) -ne 'bridge') { throw 'Expected a supported MSI installation' }
    $shortcut = Get-Shortcut
    $profileHash = Get-TreeHash $settings
    $bridgeTree = Get-TreeHash $app
    Assert-Installed bridge
    $task = if ($shortcut) { 'shortcut' } else { '""' }
    $options = "/ALLUSERS /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /TASKS=$task /MIGRATIONID=$Attempt"
    $result = $null
    # Prepare the marker outside the installation. Setup will move the
    # directory as one unit. No unflushed marker write follows detachment.
    [void](New-Item -ItemType Directory -Path $prepared -ErrorAction Stop)
    $ticket = Join-Path $prepared '.migration-id'
    $stream = [IO.File]::Open($ticket,'CreateNew','Write','None')
    try {
        $bytes = [Text.Encoding]::ASCII.GetBytes($Attempt)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
    } finally { $stream.Dispose() }
    Save-State 'detaching'
    try {
        Arm-Updater
        Sync-Transaction
        Assert-Installed bridge
        Invoke-Bridge x
        Assert-Settings
        if ((Get-Owner) -ne 'none' -or (Test-Path $app) -or (Get-Shortcut)) { throw 'MSI not detached' }
        [MigrationOwner]::FlushRegistration()
        Save-State 'installing'
        Sync-Transaction
        Assert-Partial $prepared
        if (@(Get-ChildItem -LiteralPath $prepared -Force).Count -ne 1 -or
            (Get-Owner) -ne 'none' -or (Test-Path $app)) { throw 'Unsafe installation boundary' }
        Write-Host 'TRACE detached registry and transaction checkpoint persisted'
        Assert-Package $setup $plan.setup $plan.successor
        $job = Start-Process $setup -ArgumentList $options -Wait -PassThru
        $result = $job.ExitCode
        if ($result -ne 0) { Save-State 'failed' }
        Write-Host "TRACE Setup exit $($job.ExitCode)"
    } finally {
        Assert-Idle
        $phase = (Get-Content $journal -Raw | ConvertFrom-Json).phase
        Resolve-Transaction $phase
    }
    if ((Get-Content $journal -Raw | ConvertFrom-Json).phase -eq 'restored') { exit 10 }
    if ($result -ne 0) { throw 'Setup did not complete successfully' }
} finally {
    try {
        # Normal exit (including a handled failure) cancels the fallback.
        if ($retryArmed) {
            $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($once,$true)
            if ($k) {
                try {
                    if ($k.GetValue("$value.Retry") -ceq $command) {
                        $k.DeleteValue("$value.Retry",$false)
                        $k.Flush()
                    }
                } finally { $k.Dispose() }
            }
        }
    } finally {
        foreach ($stream in $locks) { $stream.Dispose() }
        $gate.Dispose()
    }
}
