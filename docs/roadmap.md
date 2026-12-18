# Ideas not built yet

These were considered while building the Mac app and the text clean-up. Nothing here exists yet. They're roughly grouped, not ranked.

## Mac app

- **Combinations with a regular key.** The dictation key is limited to modifier keys. Supporting combinations like ⌃⌥Space needs an event tap to stop the Space from typing.
- **Toggle mode.** Tap once to start and tap again to stop, as an alternative to holding. The phone app already offers both.
- **Cancel a recording.** Press Esc while holding to throw the recording away. The phone has an X for this.
- **Pair the Mac app with another machine.** The installer pairs it with the bridge on the same Mac. A pairing screen would let it use a bridge elsewhere.
- **Ranked microphones with automatic fallback.** The phone app keeps a preference list and falls back when a headset disconnects. The Mac app picks one input, or the system default with Bluetooth inputs swapped for the built-in mic.
- **Context-aware insertion in more apps.** The Mac app fits the text to the cursor wherever the focused field exposes its text through Accessibility. Electron apps such as Slack often don't unless they're asked to turn accessibility on; Terminal never does.
- **Skip secure fields.** The phone hides its bubble in password, number and phone fields. The Mac app could refuse to paste when a secure text field has focus.
- **Mute other audio while dictating.** Pause or duck music and video while the dictation key is held.
- **Optional saved history.** "Recent" is in memory only, by design. An opt-in history kept on disk, with a set lifetime, would survive restarts.
- **Signed, notarized release build.** This would let other people install the Mac app without building it.

## Text clean-up (bridge, so it helps every client)

- **Smart capitalisation.** Capitalise after spoken punctuation and line breaks. Fix "i" to "I".
- **Spoken lists.** "Bullet point …", or "number one … number two …", become a formatted list.
- **Repeated-word cleanup.** "the the" becomes "the", and false starts like "I want, I want to" become "I want to".
- **Emails and URLs.** "name at example dot com" becomes `name@example.com`, and "example dot com slash pricing" becomes `example.com/pricing`.
- **Number formatting.** "twenty five percent" becomes "25%", "three thirty pm" becomes "3:30 pm", and "two thousand dollars" becomes "$2,000".
- **Settings over the bridge API.** Add authenticated `GET`/`PUT /settings` endpoints. The Mac Settings window could then edit a bridge on another machine, and the phone app could get a custom-words screen.
- **Per-app styles.** Apply different rules depending on the app, for example no emoji in email and casual style in chat. This needs clients to send the app name.

## Bridge and hosting

- **Mac-first, VPS fallback.** Use the Mac when it's awake. Otherwise use an always-on Linux VPS running whisper.cpp `small.en`. The simplest version is a second bridge on the VPS, with clients trying the Mac first.
- **Optional connection without Tailscale.** As of December 18, 2026, David is previewing "Private Flow Direct" on the `pear-pair` branch of [his repo](https://github.com/davidguttman/private-flow/tree/pear-pair). The phone finds the computer through a public peer-to-peer network (HyperDHT) and connects to it directly over an encrypted link, with no Tailscale account or port forwarding. It's a separate preview app, not in his main version or any release, and some mobile networks and firewalls block it, so Tailscale stays as the fallback. This fork still requires Tailscale. Once David's version is released, offering it here as an option would mean reworking the installer (which requires Tailscale) and the Mac app (which reaches the bridge at its Tailscale address), and adding Node 22 to the requirements.
- **Streaming partial results.** Show words while you're still talking. This needs a streaming-capable model path.

## Other clients

- **iPhone.** A separate Swift project: either a keyboard extension with a host app, or a Shortcut. See [mac-and-qwen.md](mac-and-qwen.md#an-iphone-app-would-be-separate).
- **Linux and Windows desktop.** A small hold-to-talk client like the Mac app. On Linux, Voxtype already covers this.
