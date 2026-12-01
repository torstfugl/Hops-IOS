# Hops for iOS

A personal-use iPhone/iPad port of Hops: search YouTube Music and play songs, with
**background playback**, lock-screen / Control Center controls, headphone buttons,
interruption handling (calls, Siri) and autoplay of related songs.

Three tabs: **Home** (YouTube Music's home feed with mood chips), **Search** (recent
searches, live suggestions, All / Songs / Albums / Artists / Playlists), and **Library**
(recently played; sign-in, liked songs, playlists and downloads are next). Albums,
playlists and artists open as pages with a back button, Play and Shuffle.

It is a native SwiftUI app. It talks to YouTube Music the same way the desktop app does
(search and radio through the web client, the visionOS player client for plain AAC stream URLs, so no yt-dlp, Node or signature solving is needed).

Planned next: sign-in with your library and liked songs, lyrics, downloads, crossfade.
Not planned: jam, scrobbling, equalizer.

## Building without a Mac

The workflow `.github/workflows/ios.yml` builds an **unsigned** `Hops.ipa` on a GitHub
macOS runner (Actions → "iOS build" → Run workflow, or push to `main`) and
uploads it as the `Hops-unsigned-ipa` artifact. The Xcode project is generated from
`project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen), so no
`.xcodeproj` is committed. This repo is public, so macOS runner minutes are free.

## Installing on your iPhone

The `.ipa` has to be signed with your own Apple ID or developer certificate. From
Windows or Linux:

- **Sideloadly** (Windows/macOS): drag in the `.ipa`, sign in with your Apple ID, install.
- **AltStore / SideStore**: install the store app once, then open the `.ipa` from it and
  let it refresh the signing in the background.
- With a paid Apple Developer account, signing lasts a year; a free Apple ID lasts 7 days
  and the app must be re-signed (AltStore/SideStore do this automatically on Wi-Fi).

Free accounts also limit you to 3 sideloaded apps. Bundle ID is `dev.hops.ios`; the tools
above rewrite it to one tied to your account.

## Layout

- `project.yml`: XcodeGen spec (iOS 16+, `audio` background mode in Info.plist).
- `Hops/YTMClient.swift`: InnerTube client (search, radio, stream resolution).
- `Hops/PlayerService.swift`: queue, AVPlayer, audio session, lock-screen controls.
- `Hops/ContentView.swift`, `NowPlayingView.swift`: the UI.

## Credit and license

A port of the logic of [ytm-rs / Hops](https://github.com/grapedjuice/ytm-rs) (GPL-3.0) to
Swift: its InnerTube request shapes and parsing. This repo is therefore GPL-3.0 too (see
`LICENSE`). Unofficial; not affiliated with YouTube or Google. For personal use.

## Building on Codemagic instead

If GitHub Actions isn't available, `codemagic.yaml` builds the same unsigned `.ipa` on
[Codemagic](https://codemagic.io): add this repo there, choose the `ios-unsigned`
workflow, start a build, then download `Hops.ipa` from the build's artifacts.
