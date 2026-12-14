@echo off
chcp 65001>nul
setlocal DisableDelayedExpansion
set NETDIR=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319
if not exist "%NETDIR%\csc.exe" set NETDIR=%WINDIR%\Microsoft.NET\Framework\v4.0.30319
if not exist "%NETDIR%\csc.exe" (
  echo Не найден компилятор C# из .NET Framework.
  exit /b 1
)
set WPF=%NETDIR%\WPF
for %%R in ("%~dp0..") do set ROOT=%%~fR
set SRC=%ROOT%\src

rem Для выпуска MAGICKEYS_BUILD_METADATA указывает на JSON подтверждённого номера.
rem Обычная сборка работает и без Git. Архиву исходников не нужна история родительской папки.
set "MK_BRANCH="
set "MK_SOURCE="
set "MK_COUNT=0"
set "MK_SHALLOW="
if exist "%ROOT%\.git" (
  for /f "delims=" %%I in ('git -C "%ROOT%" symbolic-ref --quiet --short HEAD 2^>nul') do set "MK_BRANCH=%%I"
  for /f "delims=" %%I in ('git -C "%ROOT%" rev-parse --verify HEAD 2^>nul') do set "MK_SOURCE=%%I"
  for /f "delims=" %%I in ('git --no-replace-objects -C "%ROOT%" rev-list --count HEAD 2^>nul') do set "MK_COUNT=%%I"
  if defined MAGICKEYS_BUILD_METADATA for /f %%I in ('git -C "%ROOT%" rev-parse --is-shallow-repository') do set "MK_SHALLOW=%%I"
)
if defined MAGICKEYS_BUILD_METADATA (
  if not "%MK_SHALLOW%"=="false" (
    echo Для выпуска нужна полная история Git.
    exit /b 1
  )
  git --no-replace-objects -C "%ROOT%" diff --quiet HEAD --
  if errorlevel 1 (
    echo Для выпуска нужны исходники без изменений.
    exit /b 1
  )
)
set "TOOL=%TEMP%\MagicKeys-BuildMetadata-%RANDOM%-%RANDOM%.exe"
"%NETDIR%\csc.exe" /nologo /target:exe /codepage:65001 /out:"%TOOL%" /r:System.Web.Extensions.dll ^
  "%SRC%\BuildInfo.cs" "%ROOT%\tools\BuildMetadata.cs" || exit /b 1
"%TOOL%" "%SRC%\BuildInfo.g.cs"
set "RC=%errorlevel%"
del "%TOOL%" >nul 2>&1
if not "%RC%"=="0" exit /b 1

"%NETDIR%\csc.exe" /nologo /target:winexe /optimize+ /platform:anycpu /codepage:65001 ^
  /out:"%ROOT%\MagicKeys.exe" /win32icon:"%ROOT%\MagicKeys.ico" ^
  /resource:"%ROOT%\installer\inno\Migration.ps1",WindowsDelivery.Migration ^
  /resource:"%ROOT%\CHANGELOG.ru.md",changelog ^
  /resource:"%SRC%\Changelog.dev.ru.md",changelog.dev.ru ^
  /r:System.dll /r:System.Core.dll /r:System.Xml.dll /r:System.Web.Extensions.dll ^
  /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.Management.dll ^
  /r:"%NETDIR%\System.Xaml.dll" ^
  /r:"%WPF%\WindowsBase.dll" /r:"%WPF%\PresentationCore.dll" /r:"%WPF%\PresentationFramework.dll" ^
  "%SRC%\BuildInfo.cs" "%SRC%\BuildInfo.g.cs" "%SRC%\Updater.cs" "%SRC%\ReleasePolicy.cs" "%SRC%\UpdateSession.cs" "%SRC%\MigrationStartup.cs" "%SRC%\Diag.cs" "%SRC%\Iconography.cs" "%SRC%\Native.cs" "%SRC%\Models.cs" "%SRC%\AppleDriver.cs" "%SRC%\AppleDriverSetup.cs" "%SRC%\KeyWatch.cs" "%SRC%\KeyboardBattery.cs" "%SRC%\AppleLayout.cs" "%SRC%\Input.cs" "%SRC%\MacKeys.cs" "%SRC%\Actions.cs" "%SRC%\Brightness.cs" ^
  "%SRC%\Settings.cs" "%SRC%\Devices.cs" "%SRC%\Elevated.cs" "%SRC%\KeyboardArt.cs" "%SRC%\KeyboardGlyphs.cs" "%SRC%\Engine.cs" ^
  "%SRC%\Changelog.cs" "%SRC%\ChangelogWindow.cs" ^
  "%SRC%\Theme.cs" "%SRC%\Fluent.cs" "%SRC%\Osd.cs" "%SRC%\MainWindow.cs" "%SRC%\App.cs"

if errorlevel 1 exit /b 1
echo Готово: %ROOT%\MagicKeys.exe
