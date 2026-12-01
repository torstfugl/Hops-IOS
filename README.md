# Hops for iOS

A personal-use iPhone/iPad port of Hops: search YouTube Music and play songs, with
**background playback**, lock-screen / Control Center controls, headphone buttons,
interruption handling (calls, Siri) and autoplay of related songs.

Four tabs that cross-fade: **Home** (YouTube Music's home feed with mood chips), **Search** (recent
searches, live suggestions, All / Songs / Albums / Artists / Playlists), **Library**
(sign in with Google for your liked songs, playlists, albums, artists, history and
personalised Home; recently played works signed out). Albums,
playlists and artists open as pages with a back button, Play and Shuffle.

It is a native SwiftUI app. It talks to YouTube Music the same way the desktop app does
(search and radio through the web client, the visionOS player client for plain AAC stream URLs, so no yt-dlp, Node or signature solving is needed).

Planned next: downloads, crossfade, and the Better Lyrics API as another lyrics source (it needs a Cloudflare Turnstile check).
Not planned: jam, scrobbling, equalizer.

## Building without a Mac

The workflow `.github/workflows/ios.yml` builds an **unsigned** `Hops.ipa` on a GitHub
macOS runner (Actions → "iOS build" → Run workflow; it does not run on push) and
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

## Signing in

Library > Sign in with Google opens Google's own sign-in page in a web view. Once it lands
on music.youtube.com, the youtube.com cookies are read, checked, and saved in the iOS
Keychain; the web view keeps nothing. Requests are signed with `SAPISIDHASH` the way the
website does, and the cookies Google rotates are saved as they arrive so the session stays
valid. If Google shows "this browser may not be secure", tell me, since that needs a different route.

## Lyrics

Now Playing has a lyrics button. Word-by-word lyrics come from Unison, line-synced from
LRCLib, with YouTube Music's own plain lyrics as a fallback; the line being sung is
highlighted word by word where the source times its words, and tapping a line seeks to it.

## The ytm-rs look

Dark, white accent by default (Settings › Accent colour: other colours, a custom one, or
follow the album art), frosted glass for the player and tab bar, the playing song's colour
behind every screen, and on Now Playing: an animated cover background that drifts and
breathes while music plays, an ambient glow behind the cover, a seek knob that only shows
while you touch the bar, and controls that fade away on the lyrics. Each is a toggle under
Settings › Now playing.
