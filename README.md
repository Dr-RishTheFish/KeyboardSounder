![Keyboard Sounder mockups showing the Sound Packs library and menu bar controls](docs/images/cover.png)

# Keyboard Sounder

[**Try the interactive demo**](https://keyboard-sounder.vercel.app/) · [Watch the 24-second video](https://youtu.be/_Nh3zIWA0zQ) · [Subscribe on YouTube](https://www.youtube.com/@idkllm?sub_confirmation=1)

Give your Mac keyboard a different sound. Pick a switch in the menu bar, drag the **Tone & Pitch** pad, and hear the change as you type. Mouse clicks have their own sound profile.

**[Build on macOS](#build-on-macos) · [Import a sound pack](#import-a-sound-pack) · [Automate](#automate) · [Troubleshoot](#troubleshoot)**

## Find your sound

Start with **Crystal Purple** for a crisp tap or **Oreo** for a deeper one. Open **Settings → Sound Packs** and try the same profile on a letter, the space bar, and Return. Each has its own attack and release.

| Control | What to try |
| --- | --- |
| **Switch Profile** | Choose from eight synthesized keyboard profiles. Click **Test Key** to preview the selection. |
| **Tone & Pitch** | Drag left for warmth or right for brightness. Move up for a crisper sound or down for a deeper one. |
| **Spatial Audio** | Put on headphones and alternate A and L. Adjust the stereo width in **Audio & Tone**. |
| **Mouse Sounds** | Choose Omron D2F, Kailh GM 8.0, Silent Tactile, or an imported mouse profile. |
| **Smart Rules** | Mute during calls when the microphone is active, require headphones or external audio, or exclude individual apps. |

Press **⌘ ⇧ K** to toggle sounds from any app. You can change the shortcut in **Settings → General**.

## Build on macOS

This repository ships source code. You'll need macOS 14 or later, Xcode 16 or later with Swift 6, and [XcodeGen](https://github.com/yonaskolb/XcodeGen). With Homebrew installed, run the following in Terminal.

```sh
brew install xcodegen
git clone https://github.com/Dr-RishTheFish/KeyboardSounder.git
cd KeyboardSounder
xcodegen generate
open KeyboardSounder.xcodeproj
```

1. In Xcode, select the **KeyboardSounder** scheme and **My Mac**, then press **⌘R**. Xcode resolves [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) on the first build.
2. Look for the keyboard icon in the **menu bar**. The app runs without a Dock icon.
3. Allow **KeyboardSounder** in **System Settings → Privacy & Security → Input Monitoring**. Choose **Quit & Reopen** if prompted.
4. Type in a regular text field. Open the menu bar popover to adjust the volume.

### Keep permission across rebuilds

The default build uses local ad hoc signing. macOS may ask for Input Monitoring again when the binary changes. If you have an Apple Development certificate, create a file named `Signing.local.xcconfig` next to `project.yml` with your own team ID.

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_IDENTITY = Apple Development
```

Git ignores this file. Both Debug and Release builds read it automatically.

## Import a sound pack

Download a ZIP from the [Mechvibes library](https://mechvibes.com/sound-packs), then open **Settings → Sound Packs**.

| Choose | Supported packs | After import |
| --- | --- | --- |
| **Import Keyboard…** | Mechvibes V1 and V2, plus native Keyboard Sounder keyboard packs | The new profile becomes active in **Switch Profile**. |
| **Import Mouse…** | Mechvibes V2 mouse packs | Mouse sounds turn on and the new pack appears in **Mouse Profile**. |

Select a ZIP containing one pack, its extracted folder, or its `config.json`. For a native keyboard pack, select `pack.json`. Keep the referenced audio files alongside the manifest. WAV, MP3, and FLAC decode locally. For OGG packs, install FFmpeg with `brew install ffmpeg` before importing.

The importer handles a single recording split into timed clips and packs with a separate file per input. V2 can assign different sounds to press and release. Mouse mappings include left, right, middle, buttons 4 and 5, and discrete wheel ticks in either direction. Continuous trackpad gestures stay silent. [Mechvibes format guide](https://github.com/hainguyents13/mechvibes/blob/main/docs/soundpack-config-v2.md)

**Open Packs Folder** reveals the imported copies in `~/Library/Application Support/KeyboardSounder/Packs`. The original downloads stay in place.

## Automate

Use Apple Shortcuts or call the app's URL scheme from Terminal. Each command below takes effect immediately.

```sh
open 'keyboardsounder://pack/oreo'
open 'keyboardsounder://volume/35'
open 'keyboardsounder://spatial/on'
open 'keyboardsounder://mouse/off'
open 'keyboardsounder://toggle'
```

## Privacy

[Privacy notice and controls](https://keyboard-sounder.vercel.app/notices.html#privacy) · [Third-party notices and demo credits](THIRD_PARTY_NOTICES.md)

Muting audio leaves input monitoring and aggregate counting active. Quit the app to stop monitoring or revoke Input Monitoring in macOS settings. Use **Stats → Reset All Stats** to clear counts.

Keyboard Sounder uses a listen-only macOS event tap to match physical keys and buttons to sounds. It skips events while Secure Event Input is active. The **Stats** tab uses local counts, typing speed, and profile usage. Typed text is never saved. The microphone mute rule checks device activity without recording audio.

## Troubleshoot

**Test Key works, but typing is silent.** Check Input Monitoring for the copy of KeyboardSounder you launched. If you rebuilt the app and the switch is already on, remove the old entry and add the current app. Reopen it and check the status pill for a mute rule.

**A ZIP fails to import.** Extract it and select the pack's `config.json` directly. Check that the referenced recordings are present and that you chose the matching keyboard or mouse importer.

## Rights and reuse

This is a public source repository. Keyboard Sounder’s original source code is licensed under the MIT License. Third-party assets, fonts, sound recordings, and dependencies retain their respective licenses. Third-party licenses cover only their respective materials. For reuse inquiries, contact [Rishab Ohri](https://www.linkedin.com/in/rishab-ohri-7a053b227/).

## Development

The generated Xcode project is ignored. Run `xcodegen generate` after adding source files or changing [project.yml](project.yml).

```sh
xcodebuild test -scheme KeyboardSounder -destination 'platform=macOS'
```

- [App](Sources/App) wires together input, playback, settings, and automation. [UI](Sources/UI) contains the SwiftUI popover and settings tabs.
- [Audio](Sources/Core/Audio) mixes samples through an AVAudioSourceNode. [C11 atomics](Sources/CAudioAtomics) back the command queue.
- [Sound packs](Sources/Core/SoundPacks) handles discovery, conversion, and decoding. The [synthesizer](Scripts/generate_packs.py) regenerates the bundled 48 kHz WAVs with the Python standard library.

Keyboard Sounder is an independent macOS project. Thanks to [Mechvibes](https://github.com/hainguyents13/mechvibes) for documenting the pack format and maintaining the community library.
