# Agent Notch

[![Build](https://github.com/paulp143/agent-notch/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/paulp143/agent-notch/actions/workflows/build.yml)

A macOS notch app that shows what your Claude Code sessions are doing.

> [!IMPORTANT]
> Agent Notch is an independent community project. It is **not affiliated with, endorsed by, or sponsored by Anthropic**. Claude and Claude Code are trademarks of Anthropic.
>
> Agent Notch is a fork of [boring.notch](https://github.com/TheBoredTeam/boring.notch) and is not affiliated with TheBoredTeam. Please report issues with Agent Notch [here](https://github.com/paulp143/agent-notch/issues), not upstream.

## Status

Early development. Right now Agent Notch works like boring.notch under its own name and bundle ID. There are no prebuilt releases and no automatic updates yet.

## Planned features

- [ ] Live status of Claude Code sessions in the notch (working, waiting, done), delivered through Claude Code hooks and a local Unix socket
- [ ] Approve or deny Claude Code permission requests from the notch
- [ ] Answer questions from Claude Code (choices, multiple choice, free text)
- [x] Everything boring.notch already does: music controls, calendar, file shelf, HUD replacement

## Running alongside boring.notch

Agent Notch uses its own bundle ID (`com.agentnotch.app`), so its settings, data and system permissions are separate from boring.notch. Both apps draw over the notch and use the same default keyboard shortcuts, so if you run both, turn off the notch or HUD in one of them.

## Building from source

### Prerequisites

- macOS 15.6 or later to build (the app itself runs on macOS 14 Sonoma or later)
- Xcode 26 or later

### Build

```bash
git clone https://github.com/paulp143/agent-notch.git
cd agent-notch
open boringNotch.xcodeproj
```

In Xcode, choose the `boringNotch` scheme and press `Cmd + R`.

Command-line build without code signing (same as CI):

```bash
xcodebuild build -project boringNotch.xcodeproj -scheme boringNotch -configuration Debug \
  -destination "platform=macOS" -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
```

Run the unit tests of the agent status core (no Xcode project needed):

```bash
swift test --package-path Packages/AgentStatusCore
```

## Origin and license

Agent Notch is based on [boring.notch](https://github.com/TheBoredTeam/boring.notch) by [TheBoredTeam](https://github.com/TheBoredTeam) and its contributors. Like the original, it is licensed under the [GNU General Public License v3.0](LICENSE) and comes without any warranty.

For third-party licenses and attributions, see [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).

### Acknowledgments

- [boring.notch](https://github.com/TheBoredTeam/boring.notch): the app this fork is built on. If you like it, consider [supporting the boring.notch authors on Ko-fi](https://www.ko-fi.com/alexander5015).
- [MediaRemoteAdapter](https://github.com/ungive/mediaremote-adapter): Now Playing support on macOS 15.4+.
- [NotchDrop](https://github.com/Lakr233/NotchDrop): the basis of the first version of the shelf feature in boring.notch.
- Original icon by [@maxtron95](https://github.com/maxtron95).
