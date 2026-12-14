# Changelog

**English** · [Русский](CHANGELOG.ru.md)

All notable changes to MagicKeys. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- MagicKeys can now download updates automatically on unmetered connections. You choose when to install them.

### Changed

- About shows the build ID and a DEV or BETA badge for early builds. Changing the update channel leaves the installed build label unchanged.

### Fixed

- Windows Installer restores the previous version of MagicKeys when an upgrade rolls back, even after the executable has been replaced.
- Update checks include older pages of GitHub releases and verify the signed installer's product and version before starting it.

## [0.2.4] - 2026-12-10

### Fixed

- The Apple driver setup button restores MagicKeys assignments for F14–F16 on affected keyboards.
- Update checks recognize SemVer alpha and beta releases on the Dev channel and still recognize existing release tags.

## [0.2.3] - 2026-11-13

### Changed

- The README installed next to the program is now a short guide in Russian.

## [0.2.2] - 2026-08-28

### Added

- "What's new" opens as a window inside the app: the whole release history, no trip to the browser.

## [0.2.1] - 2026-08-27

### Added

- The top row shows the same icons as the real keys: brightness, Mission Control, Launchpad, playback, volume.
- Eject, forward delete, the arrows and the Caps Lock light are icons too, not words.

### Changed

- Keyboards made before 2021 are drawn with square corners, as they really are.
- The app no longer says Fn is useless: it works, it just never reaches Windows.

### Fixed

- Enter on European and Japanese keyboards no longer looks broken.

## [0.2.0] - 2026-08-27

### Added

- "Your keyboard" card: the app shows the model it recognised and marks the keys that reach Windows. Press any key to see it light up.
- Right Control can be remapped like the other modifiers.
- The app no longer offers keys you do not have: the compact Japanese keyboard has no right ⌥, yet it was offered as the Fn substitute.

### Changed

- Hints name the place where the key sits on your keyboard.
- Diagnostics show media codes by name instead of number.

### Fixed

- The Eject key can again be given an action on the Magic Keyboard with Numeric Keypad.

## [0.1.0] - 2026-08-21

### Added

- Mac shortcuts: ⌘C copies, ⌘← jumps to the start of the line, ⌥← skips a word.
- The top row does what is printed on it: volume, brightness, playback.
- Modifiers can be sent anywhere, with ready-made schemes or one key at a time.
- Apple layouts: thirty-three languages, dead keys work, nothing is installed into the system.
- Brightness of external monitors, which Windows cannot do at all.
- Keyboard battery level, which Windows does not show.
- Numeric keypad: Clear and "=" do what is printed on them again.
