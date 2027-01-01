<p align="center">
  <img src="assets/images/icon.png" alt="Svg-App icon" width="96" height="96">
</p>

<p align="center">
  <a href="https://github.com/TheodoreMeyer/Svg-App/releases">
    <img src="https://img.shields.io/github/downloads/TheodoreMeyer/Svg-App/total?logo=github&amp;label=Downloads" alt="GitHub Downloads">
  </a>
</p>

# Svg-App

Svg-App is the official Android companion for [SimpleVoice-Geyser](https://github.com/TheodoreMeyer/SimpleVoice-Geyser), bringing what Simple Voice Geyser already brings on the webUI, but now to your phone on a user-friendly app.

## What's new in 1.1.1

- **SimpleVoice-Geyser 0.2.0 support:** Svg-App now signs in the way the new plugin expects. This version works with SimpleVoice-Geyser 0.2.x servers only. If your server still runs 0.1.x, keep using Svg-App 1.1.0. Ask your server admin to update.
- **New Voice chat UI:** the Voice tab shows each player you can hear as a card with their head, a level meter, and, in the open channel, whether they are close or far and on which side. Quiet players appear as small chips below. When you speak, a card with your own level confirms you are heard.
- **Your real skin:** the Voice tab shows the actual skin head of every player, including yours, if a skin is unavailable or still loading, a pixel face is shown instead. Skins are fetched from Minecraft's official texture server, and no player name or ID is sent from your phone.
- **Groups:** if you are in a voice group, the Voice tab shows its name, whether it is closed, and its members.
- **Controls at the bottom:** the microphone, hold-to-talk or open-mic button, and speaker switch now stay at the bottom of the screen on both tabs, and a chip shows where the sound is playing.
- **Waiting for Minecraft:** if the server waits for you to enter the game, the app shows a countdown instead of failing.
- **Clearer messages:** the app tells you what to do when the server is older or newer than the app, when the server only accepts login codes, when your phone cannot handle Opus audio, when you did not join the game in time, or when voice audio stops working.
- **Android 10 or later:** audio now always uses your phone's built-in Opus codec, so Android 9 and older are no longer supported. It shouldn't affect most users, since most current phones run Android 13 or newer.
- **Call volume:** the volume buttons now change the call volume, for both the earpiece and the speaker, so your media volume is left alone.
- **Steadier speaker:** voices stay on the speaker once you turn it on. The Diagnostics sheet now also shows where Android is actually playing the voice.
- **Earpiece like a call:** with the earpiece selected, the screen turns off when the phone is at your ear, so your cheek cannot tap anything.
- **Microphone mode:** a clear "Always on" or "Push to talk" choice replaces the small checkbox.
- **Languages:** the app is available in English, Spanish, Italian and Polish, just like the plugin.

## Download

For most users, you should just download the latest apk available from [Releases](https://github.com/TheodoreMeyer/Svg-App/releases) and follow the steps below.

## Getting started

Requires **Android 10 or later** and a SimpleVoice-Geyser **0.2.x** server with app/web access enabled. Servers that only accept login codes are not supported yet; the app signs in with a username and password.

1. Install an APK (always recommended to install latest) from [Releases](https://github.com/TheodoreMeyer/Svg-App/releases), or build it from source.
2. Enter the server's web address, username, and password. Use the SimpleVoice-Geyser web port, not the Minecraft gameplay port.
3. Tap **Join**, grant microphone permission to speak, and choose Open mic or push-to-talk.

You can save your credentials, test your microphone before joining, and switch between speaker and phone earpiece. Voice and chat controls remain accessible from either tab.

PTT stops when the app is backgrounded. The notification's **Unmute** action enables Open mic so you can speak while the app is in the background.

## Build from source

With Flutter and the Android SDK installed, run from the project directory:

```sh
flutter pub get
flutter build apk --release --target-platform=android-arm64 --split-debug-info=build/symbols/arm64-v8a
```

The APK is generated at `build/app/outputs/flutter-apk/app-release.apk`. Keep the matching files from `build/symbols/arm64-v8a/` for crash diagnosis. Release builds are signed with the project's private release key, which is not part of this repository. To build a release yourself, put your own keystore and a `key.properties` file (`storeFile`, `keyAlias`, `storePassword`, `keyPassword`) in a `signing` folder next to the project folder; without it the release build stops with a missing-keystore error. Debug builds need no key.

## Credits

Textures and shared wording are credited in [assets/NOTICE.md](assets/NOTICE.md). Press Start 2P is bundled under the [SIL Open Font License](assets/fonts/OFL.txt).
