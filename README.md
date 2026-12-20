# Agent Notch

[![Build](https://github.com/paulp143/agent-notch/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/paulp143/agent-notch/actions/workflows/build.yml)

A macOS notch app that shows what your Claude Code sessions are doing.

> [!IMPORTANT]
> Agent Notch is an independent community project. It is **not affiliated with, endorsed by, or sponsored by Anthropic**. Claude and Claude Code are trademarks of Anthropic.
>
> Agent Notch is a fork of [boring.notch](https://github.com/TheBoredTeam/boring.notch) and is not affiliated with TheBoredTeam. Please report issues with Agent Notch [here](https://github.com/paulp143/agent-notch/issues), not upstream.

## Status

Version 0.1.0. Agent Notch is still early, with no automatic updates. The release is ad-hoc signed and not notarized (see [Install](#install)).

## Features

- [x] Live status of Claude Code sessions in the notch (working, waiting, done), delivered through Claude Code hooks and a local Unix socket
- [x] Approve or deny Claude Code permission requests from the notch
- [x] Answer questions from Claude Code (choices, multiple choice, free text)
- [x] Usage limits (5-hour and weekly windows) in the Agents tab and the closed notch
- [x] Hide commands in the notch, so only the tool name is shown
- [x] Everything boring.notch already does: music controls, calendar, file shelf, HUD replacement

## Install

1. Download `AgentNotch-0.1.0.dmg` from the Releases page, open it and drag **Agent Notch** to **Applications**.
2. Start the app. Because it is ad-hoc signed and not notarized, macOS blocks it the first time:
   - **macOS 14 Sonoma:** Control-click the app in Applications, choose **Open**, then confirm.
   - **macOS 15 or later:** open the app once (it is blocked), then go to **System Settings → Privacy & Security**, scroll to the message about Agent Notch and click **Open Anyway**. Alternatively, run this in Terminal:
     ```bash
     xattr -dr com.apple.quarantine "/Applications/Agent Notch.app"
     ```
3. Optional: check the download against the checksum file from the same release:
   ```bash
   shasum -a 256 -c AgentNotch-0.1.0.dmg.sha256
   ```
4. Updates are manual. Download a new version and replace the app. macOS may ask again for system permissions (Calendar, Camera, Automation) after each update, because the ad-hoc signature changes.

## Claude Code setup

1. Open **Settings → Agents** and click **Install hooks**. Agent Notch adds its own entries to `settings.json` and makes a backup first. Existing hooks are kept.
2. Restart running Claude Code sessions. They pick up the hooks only when they start.
3. The **Enable agent features** switch turns Agent Notch off. While it is off, Agent Notch stops listening and shows nothing from Claude Code. The installed hooks stay in `settings.json` but do nothing: they find no socket and exit at once, so Claude Code asks for permissions and questions in the terminal. Use **Uninstall hooks** to remove them.

## Claude config directory

Agent Notch looks for the Claude config directory in this order:

1. The override set in **Settings → Agents**
2. The `CLAUDE_CONFIG_DIR` environment variable
3. `~/.claude`

An app started from the Finder does not read `.zshrc`, so an export there is not visible to it. Use the override in the settings, or set the variable for GUI apps with `launchctl`, for example:

```bash
launchctl setenv CLAUDE_CONFIG_DIR "$HOME/.claude-work"
```

This setting does not survive a reboot. To keep it, use the override in the settings.

With several profiles (several config directories), install the hooks in each one. Uninstalling from one directory keeps the shared scripts as long as another directory still uses them.

Limitation: if you have your own status line, Agent Notch passes it through for all profiles. It cannot use a different one per profile.

## Privacy

- Agent Notch makes no network connections and collects no telemetry.
- Prompts, commands, file contents and session data are not stored or logged.
- With **Hide commands in the notch** turned on, the notch shows only the tool name (for example `Bash`). Permission requests still show the full command, so you always see what you allow.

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
- App icon: designed for Agent Notch. The original boring.notch icon is by [@maxtron95](https://github.com/maxtron95).
