# MagicKeys

**English** · [Русский](README.ru.md)

MagicKeys brings Apple keyboard shortcuts, media keys, Fn navigation and layouts to Windows 11 x64.

## Install

Download the x64 MSI from [GitHub Releases](https://github.com/rstrlnkv/MagicKeys/releases). Installation needs administrator rights. Start MagicKeys from the Start menu; it stays in the notification area when you close the window. Quit from the tray menu.

**About → Check now** checks for updates. Background checks are off by default. You can enable notifications and separately allow automatic downloads when Windows reports an unmetered connection. Installation requires a separate click. Stable considers finished releases only; Dev also considers prereleases. The updater accepts only installers signed with the project's certificate. Installing Apple's keyboard driver is optional and requires separate administrator approval.

See the [full user guide (Russian)](MANUAL.ru.md) for available controls and system changes.

## Build and test

On Windows 11 with the .NET Framework 4.x C# compiler, use a full Git checkout:

```bat
scripts\build.cmd
tests\run.cmd
```

The build produces `MagicKeys.exe` in the repository root. To package an MSI, run `installer\build-msi.cmd`; it downloads WiX through NuGet. Unsigned builds are not accepted by the updater.

## Licence

[GPL-3.0 or later](LICENSE). See [NOTICE.md](NOTICE.md) for third-party data and [SECURITY.md](SECURITY.md) for vulnerability reporting.
