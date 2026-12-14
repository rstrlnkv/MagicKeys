# Exercise the real batch control flow with disposable test executables.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ("MagicKeys exit " + [guid]::NewGuid())
$tests = Join-Path $root 'tests'
$utf8 = New-Object Text.UTF8Encoding($false)
try {
    foreach ($dir in 'tests','tools','src') {
        [void][IO.Directory]::CreateDirectory((Join-Path $root $dir))
    }
    # Substitute only the product source list. Keep the runner and both compiler commands.
    $source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'run.cmd'))
    $stub = $source -replace '(?im)^set CODE=[^\r\n]*', 'set CODE='
    if ($stub -eq $source) { throw 'Cannot isolate product sources' }
    [IO.File]::WriteAllText("$tests\run.cmd", $stub, $utf8)
    foreach ($file in 'tools\BuildMetadata.cs','CHANGELOG.ru.md','src\Changelog.dev.ru.md') {
        [IO.File]::WriteAllText((Join-Path $root $file), '', $utf8)
    }
    [IO.File]::WriteAllText("$root\src\BuildInfo.g.cs", '// BuildIdentifier', $utf8)
    foreach ($name in 'SettingsTests','WindowTests') {
        $program = @"
namespace MagicKeys {
    class $name {
        public static int Main(string[] args) {
            System.Console.WriteLine("ran-$name-" + args.Length);
            return int.Parse(System.Environment.GetEnvironmentVariable("MK_EXIT_$name"));
        }
    }
}
"@
        [IO.File]::WriteAllText("$tests\$name.cs", $program, $utf8)
    }
    function Test-Runner([int]$settings, [int]$window, [bool]$updater) {
        $arg = if ($updater) { '--updater-only' } else { '' }
        $output = & $env:ComSpec /d /c "set MK_EXIT_SettingsTests=$settings&&set MK_EXIT_WindowTests=$window&&call tests\run.cmd $arg"
        $actual = $LASTEXITCODE
        $expected = if ($settings -ne 0 -or (!$updater -and $window -ne 0)) { 1 } else { 0 }
        if ($actual -ne $expected -or $output -notcontains "ran-SettingsTests-$([int]$updater)" -or
            ($output -contains 'ran-WindowTests-0') -eq $updater) {
            throw "Settings=$settings window=$window updater=$updater expected=$expected actual=$actual output=$output"
        }
    }
    Push-Location $root
    try {
        Test-Runner 0 0 $false
        Test-Runner 0 1 $true
        foreach ($code in -1,-532462766,1) {
            Test-Runner $code 0 $false
            Test-Runner 0 $code $false
            Test-Runner $code 0 $true
        }
    } finally { Pop-Location }
    Write-Output 'PASS 11 runner exit checks'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
exit 0
