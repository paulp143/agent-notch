# Agent Notch 0.1.0

Agent Notch shows the live status of your Claude Code sessions in the MacBook notch. Permission requests and questions from Claude Code can be answered right there, without switching to the terminal.

This is an early release. It is not notarized.

## Install

1. Download `AgentNotch-0.1.0.dmg` from the assets of this release and open it.
2. Drag **Agent Notch** into **Applications**.
3. Start the app from Applications.

Replace the version in the file names with the version you downloaded.

## Gatekeeper

The app is ad-hoc signed and **not notarized** by Apple, so macOS blocks the first start. Open it once with one of these methods:

- **macOS 14 (Sonoma):** Control-click (right-click) **Agent Notch** in Applications and choose **Open**. Confirm in the dialog.
- **macOS 15 (Sequoia) and later:** Try to open the app once, then go to **System Settings → Privacy & Security**, scroll to the message about Agent Notch and click **Open Anyway**.
- **Terminal alternative:** run `xattr -dr com.apple.quarantine "/Applications/Agent Notch.app"`.

Only do this for a download from this repository's Releases page.

## Verify the download

Each release contains a SHA-256 checksum file. Download `AgentNotch-0.1.0.dmg.sha256` into the same folder as the DMG and run:

```sh
shasum -a 256 -c AgentNotch-0.1.0.dmg.sha256
```

Replace the version with the one you downloaded. The output must end with `OK`.

## Requirements

- macOS 14 or later.
- Claude Code.

## Notes

- Updates are manual. Download the new DMG and replace the app.
- Because the app is ad-hoc signed, macOS may ask again for system permissions (for example Calendar, Camera or Automation) after an update.

---

Agent Notch is an independent community project. It is not affiliated with Anthropic or TheBoredTeam.
