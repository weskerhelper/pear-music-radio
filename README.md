# Pear Music (YouTube Music Radio)

Pear Music adds a custom radio station and phone app for Pear Desktop playing YouTube Music. The station plays through the game's radio, and the phone app runs through VISE.

This release is for the tested Windows game runtime and game build 1.0.2.1. Other builds and runtimes have not been verified. It is an independent mod, with no affiliation with Pear Desktop, YouTube, Rockstar Games, or Take-Two Interactive.

## Requirements

- [VISE](https://github.com/letilav0/VISE) installed in the launcher folder used to run the game, tested with Vodka on game build 1.0.2.1.
- [Pear Desktop](https://github.com/pear-devs/pear-desktop) running a YouTube Music playlist. Start a song once in Pear so Windows exposes its media session.
- Windows 11 x64. The radio uses Windows media controls and WASAPI process loopback.

## Install

1. Close the game and its launcher. Find the folder you launch the game from, containing `vise_core.dll`, `plugins`, and `scripts`. Depending on your setup, this may be the game folder or a separate runner folder.
2. Back up any existing Pear Music files, especially a customized `plugins/ytm_pear_radio.toml`. Right-click the Windows release ZIP and choose **Extract All**. Open the extracted folder, then copy **everything inside it** into your launcher folder. Merge the `plugins` and `scripts` folders. Keep your customized TOML when Windows asks about replacing it. The ZIP has both the radio and phone app; no separate installer is needed.
3. Remove or disable an older `ytm_radio.asi`, `vi_radio.asi`, Spotify Radio fork, or old YouTube Music phone script before launch. Keep one radio implementation active.
   If you used the separate RadioVolume mod, remove its `plugins\RadioVolume.asi` and `scripts\radio_volume_ui.luau`; Pear Music now includes radio volume controls.
4. Open Pear Desktop and start a playlist once. Launch the game, enter a vehicle, turn on the radio, and select **Pear Music** on the radio wheel or phone.

The radio plugin controls Pear playback. With `pause_on_start = true` (the supplied setting), Pear's desktop audio is kept low while the game is open and restored when it closes. If the game exits unexpectedly, the saved-volume journal beside the plugin supports restoration on the next launch. Check `ytm_pear_radio.log` beside the plugin for troubleshooting; do not include logs in public bug reports without reviewing their contents.

## Updates

Pear checks the latest GitHub release once in the background when the game loads. If a newer version is available, a small notice appears on the Pear Music radio wheel. The check does not install anything while the game is running.

To update automatically, close the game and launcher, then double-click **Pear Music Update.cmd** in your launcher folder (the one containing `vise_core.dll`, `plugins`, and `scripts`). It downloads the official Windows release ZIP, verifies its published SHA-256 digest, checks the package version and files, and backs up every target before replacing anything. It preserves an existing `plugins/ytm_pear_radio.toml` and restores replaced files if installation fails. Keep the launcher closed until it finishes. If the network check fails, the existing installation remains usable.

The updater in v0.4.1 and later accepts newly added Pear Music files in the mod's own `plugins`, `scripts`, and documentation paths. The updater checks every file path before installation and refuses files outside those paths. The older v0.3 updater cannot read the v0.4 package's additional documentation files, so v0.3 users need one manual upgrade.

To update manually, close the game and launcher, choose **Extract All** on the new ZIP, then copy everything inside the extracted folder into that same launcher folder. Preserve your customized `plugins/ytm_pear_radio.toml` when replacing files.

## Uninstall

Close the game and launcher. In your launcher folder (containing `vise_core.dll`, `plugins`, and `scripts`), remove only these Pear Music files: `plugins/ytm_pear_radio.asi`, `plugins/pear_phone_bridge.asi`, `plugins/ytm_pear_radio.toml`, `scripts/pear_phone.luau`, `scripts/pear_radio_hint.luau`, `scripts/pear_radio_volume.luau`, `scripts/pear_phone/icon.png`, `Pear Music Update.cmd`, `pear-music-updater.ps1`, and `pear-music-version.txt`. Back up the TOML first if you customized it. You may also remove Pear Music's log and state files beside the radio plugin after confirming your desktop audio has returned to its normal level. Leave VISE, the launcher, and unrelated mods in place.

## Controls

| Where | Controller | Keyboard |
| --- | --- | --- |
| Radio station, next/previous | Hold D-pad Left and double-press RT/LT (PlayStation: R2/L2); release between presses | Open the wheel with Q, then double-press L/J |
| Radio volume, all stations | Hold D-pad Left and press Y/B (PlayStation: Triangle/Circle) | Open the wheel with Q, then press Up/Down |
| Phone, open | Select Pear Music tile | F8 while the phone is open |
| Phone, play/pause | A | Space |
| Phone, next/previous | RB/LB | L/J |
| Phone, close | B | Escape |

Keyboard phone navigation uses the arrow keys. The phone panel changes button prompts for Xbox, PlayStation, and keyboard input.
The player draws onto the phone's in-game screen while the handset is open. Close the phone to close the player. This requires VISE's native game drawing backend.
Pear Music uses the current song's album title, or looks it up by song title and artist, then requests that album's cover from TheAudioDB. The phone accepts only an exact matching album image with at least 500 source pixels in each direction. If no album cover is available, it uses Pear Desktop's Windows media thumbnail instead. The lookup runs in the background when the song changes and needs an internet connection but no Pear Desktop setting or personal API key. TheAudioDB's album image can differ from the one shown in Pear Desktop. Pear's fallback thumbnail may be song or video artwork rather than an album cover.
VISE places the Pear Music tile in the next available phone slot and adds pages when needed. The player closes if another VISE app takes ownership of the phone screen.
The wheel shows previous/next hints with controller button icons or keyboard keycaps beside the song text only while Pear Music's radio wheel is open. They switch between Xbox LT/RT, PlayStation L2/R2, and keyboard J/L. A double press must complete within 450 ms; releasing the wheel button cancels it.
The volume slider sits below the song text on every station. It uses the game's 0–10 radio volume setting and shows prompts for the most recently used controller or keyboard.

The player ZIP includes this guide and the license notices in its `Pear Music Docs` folder. License and credits are in [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Report a problem or suggest an improvement

Use the [guided issue forms](https://github.com/weskerhelper/pear-music-radio/issues/new/choose). The bug form asks for the setup and exact steps needed to reproduce the problem. Review any log excerpt or screenshot for private paths, song titles, or account details before posting.

## Known limits

- This release has been tested primarily on one Windows setup. The current audio handoff and vehicle-return fixes need broader testing.
- The phone bridge depends on VISE's UI bridge layout used by the tested runtime; another VISE build may need adjustment.
- The mod reads the current Pear media session. If Pear does not expose one, the station cannot start it until a playlist has been played in Pear once.
