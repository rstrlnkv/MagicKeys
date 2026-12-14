# Unit test the controller's actual file checks without executing its entry point.
param([string]$Controller,[string]$Product,[string]$Sandbox)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if ($Product -notin 'MagicKeys','DIIISPL' -or
    [IO.Path]::GetFullPath($Controller) -ne (Join-Path $PSScriptRoot 'Migration.ps1') -or
    (Test-Path -LiteralPath $Sandbox)) { throw 'Require a fresh test directory and adjacent controller' }
[void](New-Item -ItemType Directory -Path $Sandbox)
$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($Controller,[ref]$null,[ref]$errors)
if ($errors.Count) { throw 'Controller syntax' }
foreach ($functionName in 'Assert-Plain','Get-Digest','Get-Inventory','Assert-Partial') {
    $def=$ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName},$true)
    . ([scriptblock]::Create($def.Extent.Text))
}
$Attempt=[guid]::NewGuid().ToString('N')
$proofFile=Join-Path $Sandbox '.migration-id'
$exeFile=Join-Path $Sandbox "$Product.exe"
[IO.File]::WriteAllText($proofFile,$Attempt)
[IO.File]::WriteAllText($exeFile,'original')
$target=[pscustomobject]@{name="$Product.exe";hash=(Get-Digest $exeFile);size=8}
$plan=[pscustomobject]@{files=@($target)}
function Blocked([bool]$allow) {
    try { Assert-Partial $Sandbox -Quarantine:$allow } catch {
        if ($_.Exception.Message -in 'Unexpected partial file','Foreign partial installation') { return }
        throw
    }
    throw 'Unexpected acceptance'
}
Assert-Partial $Sandbox
[IO.File]::WriteAllBytes($exeFile,[byte[]]::new(8))
Blocked $false
Assert-Partial $Sandbox -Quarantine
$target.size=7
Blocked $true
$target.size=8
[IO.File]::WriteAllText($proofFile,'foreign')
Blocked $true
[IO.File]::WriteAllText($proofFile,$Attempt)
$bytes=[byte[]]::new(8)
$bytes[7]=1
[IO.File]::WriteAllBytes($exeFile,$bytes)
Blocked $true
[IO.File]::WriteAllBytes($exeFile,[byte[]]::new(8))
$target.PSObject.Properties.Remove('size')
Blocked $true
Write-Host 'PASS zero-only quarantine and rejection controls'
