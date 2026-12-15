@echo off
chcp 65001>nul
setlocal EnableExtensions DisableDelayedExpansion
set "ERRORLEVEL="
set NETDIR=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319
if not exist "%NETDIR%\csc.exe" set NETDIR=%WINDIR%\Microsoft.NET\Framework\v4.0.30319
if not exist "%NETDIR%\csc.exe" (
  echo Не найден компилятор C# из .NET Framework.
  exit /b 1
)
set WPF=%NETDIR%\WPF
for %%R in ("%~dp0..") do set ROOT=%%~fR
set SRC=%ROOT%\src
set REFS=/r:System.dll /r:System.Core.dll /r:System.Xml.dll /r:System.Web.Extensions.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.Management.dll /r:"%NETDIR%\System.Xaml.dll" /r:"%WPF%\WindowsBase.dll" /r:"%WPF%\PresentationCore.dll" /r:"%WPF%\PresentationFramework.dll"
set CODE="%SRC%\BuildInfo.cs" "%SRC%\BuildInfo.g.cs" "%SRC%\Updater.cs" "%SRC%\ReleasePolicy.cs" "%SRC%\UpdateSession.cs" "%SRC%\MigrationStartup.cs" "%SRC%\Diag.cs" "%SRC%\Iconography.cs" "%SRC%\Native.cs" "%SRC%\Models.cs" "%SRC%\AppleDriver.cs" "%SRC%\AppleDriverSetup.cs" "%SRC%\KeyWatch.cs" "%SRC%\KeyboardBattery.cs" "%SRC%\AppleLayout.cs" "%SRC%\Input.cs" "%SRC%\MacKeys.cs" "%SRC%\Actions.cs" "%SRC%\Brightness.cs" "%SRC%\Settings.cs" "%SRC%\Devices.cs" "%SRC%\Elevated.cs" "%SRC%\KeyboardArt.cs" "%SRC%\KeyboardGlyphs.cs" "%SRC%\Changelog.cs" "%SRC%\ChangelogWindow.cs" "%SRC%\Engine.cs" "%SRC%\Theme.cs" "%SRC%\Fluent.cs" "%SRC%\Osd.cs" "%SRC%\MainWindow.cs" "%SRC%\App.cs"

rem Проверяем метаданные собранной программы. Не пересобираем выпуск с тем же номером.
findstr /c:"BuildIdentifier" "%SRC%\BuildInfo.g.cs" >nul 2>nul
if not errorlevel 0 exit /b 1
if errorlevel 1 (
  set "MAGICKEYS_BUILD_METADATA="
  call "%ROOT%\scripts\build.cmd" || exit /b 1
)

"%NETDIR%\csc.exe" /nologo /target:exe /platform:anycpu /codepage:65001 /define:MAGICKEYS_TESTS /main:MagicKeys.SettingsTests ^
  /out:"%ROOT%\MagicKeys.Tests.exe" %REFS% %CODE% "%ROOT%\tools\BuildMetadata.cs" "%~dp0SettingsTests.cs"
if not "%ERRORLEVEL%"=="0" exit /b 1

if /i "%~1"=="--updater-only" goto updater_only

"%NETDIR%\csc.exe" /nologo /target:exe /platform:anycpu /codepage:65001 /define:MAGICKEYS_TESTS /main:MagicKeys.WindowTests ^
  /resource:"%ROOT%\CHANGELOG.ru.md",changelog ^
  /resource:"%SRC%\Changelog.dev.ru.md",changelog.dev.ru ^
  /out:"%ROOT%\MagicKeys.WindowTests.exe" %REFS% %CODE% "%~dp0WindowTests.cs"
if not "%ERRORLEVEL%"=="0" exit /b 1

rem Compare with zero because Windows exception exit codes can be negative.
set RC=0
echo === настройки ===
"%ROOT%\MagicKeys.Tests.exe"
if not "%ERRORLEVEL%"=="0" set RC=1
echo.
echo === окно ===
"%ROOT%\MagicKeys.WindowTests.exe"
if not "%ERRORLEVEL%"=="0" set RC=1

del "%ROOT%\MagicKeys.Tests.exe" >nul 2>&1
del "%ROOT%\MagicKeys.WindowTests.exe" >nul 2>&1
exit /b %RC%

:updater_only
"%ROOT%\MagicKeys.Tests.exe" --updater-only
set RC=%ERRORLEVEL%
del "%ROOT%\MagicKeys.Tests.exe" >nul 2>&1
if not "%RC%"=="0" exit /b 1
exit /b 0
