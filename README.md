# Pear Music (YouTube Music Radio)

Pear Music adds a custom radio station and phone app for Pear Desktop playing YouTube Music. The station plays through the game's radio, and the phone app runs through VISE.

This release is for the tested Windows game runtime and game build 1.0.2.1. Other builds and runtimes have not been verified. It is an independent mod, with no affiliation with Pear Desktop, YouTube, Rockstar Games, or Take-Two Interactive.

## Requirements

- [VISE](https://github.com/letilav0/VISE) installed in the game runner folder, tested with Vodka on game build 1.0.2.1.
- [Pear Desktop](https://github.com/pear-devs/pear-desktop) running a YouTube Music playlist. Start a song once in Pear so Windows exposes its media session.
- Windows 11 x64. The radio uses Windows media controls and WASAPI process loopback.

## Install

1. Close the game and its launcher. Find the folder containing `vise_core.dll`, `plugins`, and `scripts`. This may be the game folder or a separate runner folder, depending on the setup.
2. Back up any existing Pear Music files. Extract the Windows release ZIP into that VISE folder, allowing its `plugins` and `scripts` folders to merge. The ZIP has both the radio and phone app; no separate installer is needed.
3. Remove or disable an older `ytm_radio.asi`, `vi_radio.asi`, Spotify Radio fork, or old YouTube Music phone script before launch. Keep one radio implementation active.
   If you used the separate RadioVolume mod, remove its `plugins\RadioVolume.asi` and `scripts\radio_volume_ui.luau`; Pear Music now includes radio volume controls.
4. Open Pear Desktop and start a playlist once. Launch the game, enter a vehicle, turn on the radio, and select **Pear Music** on the radio wheel or phone.

The radio plugin controls Pear playback. With `pause_on_start = true` (the supplied setting), Pear's desktop audio is kept low while the game is open and restored when it closes. If the game exits unexpectedly, the saved-volume journal beside the plugin supports restoration on the next launch. Check `ytm_pear_radio.log` beside the plugin for troubleshooting; do not include logs in public bug reports without reviewing their contents.

## Updates

Pear checks the latest GitHub release once in the background when the game loads. If a newer version is available, a small notice appears on the Pear Music radio wheel. The check does not install anything while the game is running.

To update, close the game and launcher, then double-click **Pear Music Update.cmd** in the VISE folder. It downloads the official Windows release ZIP, verifies its published SHA-256 digest, checks the package version and files, and backs up every target before replacing anything. It preserves an existing `plugins\ytm_pear_radio.toml` and restores replaced files if installation fails. Keep the launcher closed until it finishes. If the network check fails, the existing installation remains usable.

## Controls

| Where | Controller | Keyboard |
| --- | --- | --- |
| Radio station, next/previous | Hold D-pad Left and double-press RT/LT (PlayStation: R2/L2); release between presses | Open the wheel with Q, then double-press L/J |
| Radio volume, all stations | Hold D-pad Left and press Y/B (PlayStation: Triangle/Circle) | Open the wheel with Q, then press Up/Down |
| Phone, open | Select Pear Music tile | F8 |
| Phone, play/pause | A | Space |
| Phone, next/previous | RB/LB | L/J |
| Phone, close | B | Escape |

Keyboard phone navigation uses the arrow keys. The phone panel changes button prompts for Xbox, PlayStation, and keyboard input.
The wheel shows previous/next hints with controller button icons or keyboard keycaps beside the song text only while Pear Music's radio wheel is open. They switch between Xbox LT/RT, PlayStation L2/R2, and keyboard J/L. A double press must complete within 450 ms; releasing the wheel button cancels it.
The volume slider sits below the song text on every station. It uses the game's 0–10 radio volume setting and shows prompts for the most recently used controller or keyboard.

License and credits are in [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Report a problem or suggest an improvement

Use the [guided issue forms](https://github.com/weskerhelper/pear-music-radio/issues/new/choose). The bug form asks for the setup and exact steps needed to reproduce the problem. Review any log excerpt or screenshot for private paths, song titles, or account details before posting.

## Known limits

- This release has been tested primarily on one Windows setup. The current audio handoff and vehicle-return fixes need broader testing.
- The phone bridge depends on VISE's UI bridge layout used by the tested runtime; another VISE build may need adjustment.
- The mod reads the current Pear media session. If Pear does not expose one, the station cannot start it until a playlist has been played in Pear once.
