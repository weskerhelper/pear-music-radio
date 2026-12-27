# Building Pear Music from source

The Windows release ZIP already contains built plugins. These steps are for contributors who want to compile the source archive.

## Requirements

- Rust 1.100.1 with the MSVC x64 target.
- Visual Studio C++ x64 build tools.

## Build

From PowerShell in the source root, build the radio with sanitized compiler paths:

```powershell
powershell -ExecutionPolicy Bypass -File .\build-radio.ps1
```

Then, from an x64 Native Tools Command Prompt for Visual Studio in the same folder, build the phone bridge:

```bat
build-phone.cmd
```

The radio output is `radio\target\release\vi_radio.dll`; the phone bridge output is `build\pear_phone_bridge.asi`. The `vi_radio` Rust crate name comes from the MIT-licensed base. Its installed filename is `ytm_pear_radio.asi` for compatibility with existing setups.

Rust source builds generate temporary `build_script_build.exe` files under `radio\target`. Depending on a developer's Defender sample submission settings, Windows may submit those build files for analysis. The player ZIP includes only the listed runtime files; installing it does not run Rust or ship the temporary build executables.

Before a release, set the same version in `radio\Cargo.toml`, `phone\phone_bridge.cpp` (`installed_version`, plugin display version, and user agent), and `pear-music-version.txt`. Run `build-player-zip.ps1` to make the player ZIP and record its SHA-256 in the GitHub release. The in-game checker reads the latest GitHub release tag; the updater requires a matching ZIP asset and its published SHA-256 digest.

## Install a source build

Copy the following files into the folder containing `vise_core.dll`:

| Source | Destination |
| --- | --- |
| `radio\target\release\vi_radio.dll` | `plugins\ytm_pear_radio.asi` |
| `radio\ytm_pear_radio.toml` | `plugins\ytm_pear_radio.toml` |
| `build\pear_phone_bridge.asi` | `plugins\pear_phone_bridge.asi` |
| `phone\pear_phone.luau` | `scripts\pear_phone.luau` |
| `phone\pear_radio_hint.luau` | `scripts\pear_radio_hint.luau` |
| `phone\pear_radio_volume.luau` | `scripts\pear_radio_volume.luau` |
| `phone\pear_phone\icon.png` | `scripts\pear_phone\icon.png` |
| `pear-music-version.txt` | `pear-music-version.txt` |
| `pear-music-updater.ps1` | `pear-music-updater.ps1` |
| `Pear Music Update.cmd` | `Pear Music Update.cmd` |

Close the game and launcher before replacing plugins. Back up an existing config if you changed its settings.
