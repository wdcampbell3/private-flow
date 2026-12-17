# Mac app and Qwen3-ASR engine

This fork adds three things to Private Flow:

- A **Qwen3-ASR engine** for the bridge, running on Apple Silicon through MLX.
- **Text clean-up in the bridge.** It covers custom words, filler removal, spoken punctuation, spoken emoji and phrase replacements.
- A **Mac menu bar app.** You hold Fn, talk and let go, and the text is pasted where your cursor is.

The Android app and the bridge's pairing and security model are unchanged from upstream.

## Which piece is which

| Piece | Runs on | What it does | Folder |
| --- | --- | --- | --- |
| **Android app** (the "phone app") | Android phone | Floating bubble beside text fields. Records, sends audio to the bridge, inserts the text. | `app/` |
| **Bridge** | Your computer (Mac, Linux or a VPS) | Receives audio over Tailscale, transcribes it locally and cleans up the text. Every client talks to it. | `bridge/` |
| **Mac app** | macOS 14+ | Menu bar icon. Hold Fn to dictate into any Mac app. Also edits the bridge's settings. | `mac/` |
| **iPhone app** | — | Doesn't exist. See [An iPhone app would be separate](#an-iphone-app-would-be-separate). | — |

The phone and Mac apps are both clients of the same bridge. Each one pairs separately and gets its own token.

## Reference setup

This is the setup it was built and tested on:

- **Computer:** MacBook Pro 16-inch (2021), Apple M1 Max, 64 GB memory, macOS 26.5.
- **Phone:** Google Pixel 8.
- **Model:** [`mlx-community/Qwen3-ASR-1.7B-8bit`](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit). This is Qwen3-ASR 1.7B, quantized to 8-bit for MLX. It's about 2.3 GB on disk.
- **Runtime:** [`mlx-audio`](https://github.com/Blaizzy/mlx-audio) 0.6, in a private Python virtual environment.
- **Speed:** about 0.35–0.45 s from releasing the key to having the text, for a typical sentence. The model stays loaded in memory between requests.

### Why Qwen3-ASR instead of Whisper

Qwen3-ASR was already installed for another dictation app on this Mac. It was fast on Apple Silicon and accurate on conversational English. It also accepts a list of **hotwords**: names and jargon it should lean toward. That fixed most misheard names (product names, people, acronyms), which Whisper's prompt never did reliably. The whisper.cpp and Voxtype engines still work exactly as before.

### How the model was added

1. `bridge/engines.py` gained a `Qwen3MlxEngine` with the engine name `qwen3-asr`.
   - It loads the model once at startup. Loading per request would cost about 4 s, plus about 3 s of warm-up the first time.
   - It warms the model up with one second of silence.
   - It passes your custom words as hotwords on every request.
2. `--model` takes either a local model folder or a Hugging Face name such as `mlx-community/Qwen3-ASR-1.7B-8bit`. A name is fetched into the normal Hugging Face cache (`~/.cache/huggingface`). Set `HF_HUB_OFFLINE=1` so the bridge never goes online after that.
3. The bridge runs under its own virtual environment, so `mlx-audio` and its dependencies don't touch the system Python. The rest of the bridge still needs only the standard library.

## Install

### 1. Tailscale

Install Tailscale on the computer and the phone, and sign both into the same tailnet (<https://tailscale.com/download>). The bridge only listens on the computer's Tailscale address (or loopback).

On Android, make Tailscale stay on:

- **Settings → Network & internet → VPN → Tailscale → Always-on VPN**.
- **Settings → Apps → Tailscale → Battery → Unrestricted**.

If you skip these, Android can switch Tailscale off overnight. The phone app then says "failed to connect".

### 2. The bridge with Qwen3-ASR (Apple Silicon Mac)

MLX needs an Apple Silicon Mac. On Linux, an Intel Mac or a VPS, use the upstream installer (`./bridge/install.sh`) with whisper.cpp instead; everything in [Text clean-up](#text-clean-up) still applies.

Create the virtual environment, install the runtime and download the model (about 2.3 GB):

```sh
mkdir -p ~/.local/share/private-flow && chmod 700 ~/.local/share/private-flow
python3 -m venv ~/.local/share/private-flow/qwen-venv
~/.local/share/private-flow/qwen-venv/bin/pip install mlx-audio emoji
~/.local/share/private-flow/qwen-venv/bin/python -c "from huggingface_hub import snapshot_download; snapshot_download('mlx-community/Qwen3-ASR-1.7B-8bit')"
```

`emoji` is optional. Without it, the "fire emoji" style of spoken emoji is skipped, and your replacements file still works.

Try it by hand first:

```sh
~/.local/share/private-flow/qwen-venv/bin/python bridge/server.py \
  --bind "$(tailscale ip -4)" --engine qwen3-asr --model mlx-community/Qwen3-ASR-1.7B-8bit
```

#### Run it at login

Save this as `~/Library/LaunchAgents/dev.privateflow.bridge.plist`, replacing `YOUR_USER`, `PATH_TO_REPO` and `YOUR_TAILSCALE_IP`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.privateflow.bridge</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Users/YOUR_USER/.local/share/private-flow/qwen-venv/bin/python</string>
    <string>PATH_TO_REPO/bridge/server.py</string>
    <string>--bind</string><string>YOUR_TAILSCALE_IP</string>
    <string>--engine</string><string>qwen3-asr</string>
    <string>--model</string><string>mlx-community/Qwen3-ASR-1.7B-8bit</string>
  </array>
  <key>WorkingDirectory</key><string>PATH_TO_REPO/bridge</string>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>/Users/YOUR_USER/.local/share/private-flow/qwen-venv/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>PYTHONUNBUFFERED</key><string>1</string>
    <key>HF_HUB_OFFLINE</key><string>1</string>
  </dict>
  <key>Umask</key><integer>63</integer>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>/Users/YOUR_USER/Library/Logs/private-flow-bridge.log</string>
  <key>StandardErrorPath</key><string>/Users/YOUR_USER/Library/Logs/private-flow-bridge.log</string>
</dict>
</plist>
```

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.privateflow.bridge.plist
```

To restart it after pulling new bridge code:

```sh
launchctl kickstart -k gui/$(id -u)/dev.privateflow.bridge
```

The agent restarts itself every 10 seconds if it exits. That also covers Tailscale coming up after the bridge at login.

The log is `~/Library/Logs/private-flow-bridge.log`. It prints a pairing code at startup, so don't share the log.

### 3. The Android app

Build, install and pair it as described in the main [README](../README.md#build) (**Build** and **Pair a phone**). For pairing, run `python3 bridge/server.py pair` from the repo; it shows the QR code.

### 4. The Mac app

Requirements:

- macOS 14 or later.
- The Xcode Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.

**One-time: create a signing identity.** macOS ties the Microphone and Accessibility permissions to the app's signature. With a stable identity, rebuilding the app doesn't make you grant them again.

1. Open **Keychain Access → Certificate Assistant → Create a Certificate…**.
2. Enter the name **Private Flow Local**.
3. Set **Identity Type** to *Self-Signed Root* and **Certificate Type** to *Code Signing*.

`build.sh` falls back to an ad-hoc signature if the identity is missing. That works, but macOS asks for permissions again after every build.

**Build and install:**

```sh
./mac/build.sh        # builds, signs, installs "/Applications/Private Flow.app"
open "/Applications/Private Flow.app"
```

**Pair it with the bridge.** The Mac app has no pairing screen yet. It reads `~/Library/Application Support/Private Flow/config.json`. With the bridge running on the same Mac:

```sh
python3 bridge/server.py pair --no-qr        # issues a fresh code; note it
CODE=the-code-it-printed
ENDPOINT=$(cat ~/.local/share/private-flow/endpoint)
TOKEN=$(curl -s -X POST "$ENDPOINT/pair" -H 'Content-Type: application/json' -d "{\"code\":\"$CODE\"}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')
mkdir -p ~/Library/Application\ Support/Private\ Flow
printf '{"endpoint":"%s","token":"%s"}\n' "$ENDPOINT" "$TOKEN" > ~/Library/Application\ Support/Private\ Flow/config.json
chmod 600 ~/Library/Application\ Support/Private\ Flow/config.json
unset TOKEN
```

**Permissions.** On first launch, allow:

- **Microphone**.
- **Accessibility** (System Settings → Privacy & Security → Accessibility). The app needs it to notice the Fn key and to paste.

Relaunch the app after granting Accessibility.

**Free up the Fn key:**

- In **System Settings → Keyboard**, set **Press 🌐 key to** to **Do Nothing**.
- Quit any other dictation app that also uses Fn, such as Onit or macOS Dictation on Fn.

**Use it:**

- Hold **Fn**, speak, let go. The text is pasted at the cursor and fitted to the text around it (see [Text clean-up](#text-clean-up), step 6):
  - A space is added before it when it would run into a word, and after it unless a space or punctuation already follows.
  - Inside a sentence, it starts lowercase and loses the model's final period.
  - Where the field can't be read (Terminal, some Electron apps), it's pasted as-is with a trailing space.
- Presses shorter than 0.3 s, or Fn held together with another key, are ignored.
- **Menu:**
  - Status line.
  - **Recent:** the last 10 dictations; click one to copy it. These are kept in memory only.
  - **Microphone:** pick an input, or Automatic: the system default, except that a Bluetooth speaker or headset is skipped in favor of the built-in microphone.
  - **Icon:** Mic Lock or Padlock.
  - **Enabled**.
  - **Start at Login**.
  - **Settings…** (⌘,).
- **Menu bar icon:** one of two sets, picked under **Icon** in the menu. **Mic Lock** (the default, also the app icon) is a padlock whose shackle is the microphone. **Padlock** is a padlock with a microphone in its body, and shows three dots while transcribing. Both sit in a red box while recording and a green box while transcribing, and fade when dictation is off.
- **Overlay:** a small pill at the bottom of the screen shows a red dot and a live level meter while recording, then "Transcribing…".

## Text clean-up

The bridge applies these steps to every transcript, from the phone and the Mac alike. They run in this order:

1. **Pause ellipses removed** (upstream behaviour).
2. **Filler words removed:** um, uh, erm, hmm, including the punctuation around them.
3. **Custom words get their exact spelling.** For example, "north star" or "North-Star" becomes `NorthStar`, and "acme io" becomes `Acme.io`. All-lowercase words are only a hint to the model and are never rewritten.
4. **Replacements.** Your own phrase → text pairs are applied, longest phrase first.
5. **Spoken emoji.** "fire emoji" → 🔥 and "thumbs up emoji" → 👍. Any Unicode emoji name works, as long as you say "emoji" after it.
6. **Fitted to the cursor (Mac only).** The model punctuates every recording as a whole sentence. The Mac app sends the text on either side of the cursor, and the bridge uses it:
   - **Final period:** dropped when the text continues after the cursor with a lowercase word, so "Let's also| look at this." plus "And also the" gives "Let's also and also the look at this." At the end of a line or field, it's dropped only from dictations of three words or fewer, so "For example" stays a fragment. Abbreviations like "U.S." keep it, and `?` and `!` are never touched.
   - **First capital:** lowercased when the cursor is inside a sentence. "I", acronyms and custom words keep their capitals.
   - **Say "period" to force one.** This step runs before spoken punctuation, so a spoken period is always kept.
   - Clients that send no context (the phone) get the text unchanged.
7. **Spoken punctuation.** The words "period", "full stop", "comma", "question mark", "exclamation mark/point", "colon" and "semicolon" become the marks. "new line" and "new paragraph" become line breaks. After a spoken comma, colon or semicolon, the next word is lowercased, since the pause often makes the model start a new sentence. "I", acronyms and custom words keep their capitals.

Three more rules apply:

- **No comma before an emoji or replacement.** A comma the model puts right before one is dropped, so "Off we go, rocket emoji" becomes "Off we go 🚀".
- **Empty recordings are dropped.** With no speech, Qwen tends to read back its list of custom words. The bridge returns nothing for any result that is mostly a comma-separated run of three or more custom words.
- **The text from your own words is kept.** Steps 5 and 7 can each be switched off.

All settings live in `~/.local/share/private-flow/` and are re-read on every request, so changes apply to the next dictation without a restart:

- `settings.json`:

  ```json
  {
    "words": ["NorthStar", "Acme.io", "n8n"],
    "remove_fillers": true,
    "spoken_punctuation": true,
    "spoken_emoji": true
  }
  ```

- `replacements.json`:

  ```json
  { "smiley face": "🙂", "rocket ship emoji": "🚀", "my email": "me@example.com" }
  ```

The Mac app's **Settings** window edits both files. It has one word per line for custom words and `phrase = text` lines for replacements, plus switches for fillers, punctuation and emoji. It writes the files directly, so it only works when the bridge runs on the same Mac. If the bridge runs elsewhere, edit the files on that machine.

Keep filler removal on if you use custom words. Qwen writes more "um"s and "uh"s once it has hotwords.

The Mac-only switches (skip silent recordings, overlay, start/stop sounds) are stored in the app's own preferences.

## Troubleshooting

- **The phone says "failed to connect".** Tailscale is usually off on the phone or the Mac. Open Tailscale on both. Then set Always-on VPN and Unrestricted battery as described above.
- **The bubble doesn't appear in one app** (it happened in Beeper). Turn Private Flow's accessibility service off and on in Android settings, or reinstall the APK. In that case the composer was an ordinary text field; the service had got stuck.
- **The Mac app shows "Not paired with the bridge".** `config.json` is missing or its token was revoked. Pair again.
- **Nothing pastes on the Mac.** Check Accessibility permission, then relaunch the app. If you rebuilt with an ad-hoc signature, remove the old entry from the Accessibility list and add the new app.
- **"Skipped: no speech heard".** The recording never got louder than −48 dBFS. Move closer to the microphone, pick another microphone from the menu, or turn off **Skip recordings with no speech** in Settings.
- **Bridge problems.** Check the log at `~/Library/Logs/private-flow-bridge.log`.

## Security and privacy notes

- **Audio never leaves your devices and your tailnet.** The bridge listens only on loopback or a Tailscale address and rejects public bind addresses (upstream behaviour). Don't forward its port to the internet.
- **Each client has its own token.**
  - Tokens are stored hashed on the bridge.
  - On the Mac the token sits in `config.json` with mode 600.
  - To revoke all clients, stop the bridge, delete `~/.local/share/private-flow/devices.json`, start it again and re-pair.
- **Pairing codes are single-use and expire after 15 minutes.** The bridge log shows the current code, so treat the log as private.
- **The Mac app reads a little of the field you're dictating into.** Up to 80 characters on each side of the cursor are sent to the bridge with the recording, to fit the text in, and aren't stored. Password fields are never read.
- **The Mac app keeps no history on disk.** "Recent" is in memory and disappears when the app quits. During a paste, the clipboard is borrowed and then restored.
- **What a public repo contains.** It has no tokens, addresses or personal settings. Your custom words, replacements and pairing state live outside the repo, in `~/.local/share/private-flow/`.

## An iPhone app would be separate

There is no iPhone client, and it can't be a port of the Android app. iOS doesn't allow a bubble floating over other apps. It also doesn't let an app type into other apps through an accessibility service. An iPhone client would be its own Swift project and would need one of these approaches:

- **Keyboard extension plus a host app.** This is the approach Wispr Flow takes on iOS. Keyboard extensions can't use the microphone. So the keyboard's mic button opens the main app, which records in the background, sends the audio to the bridge and hands the text back for the keyboard to insert. This needs Full Access and a paid Apple Developer account; free signing expires every 7 days.
- **A Shortcut.** This is the quick version. An Action Button or Back Tap shortcut records audio, POSTs it to the bridge's `/transcribe` endpoint with the token, and copies the result. You then paste it yourself. Nothing has to be installed.

The bridge needs no changes either way. A client only needs to:

1. Pair with `POST /pair {"code": "..."}`, which returns a token.
2. Send 16 kHz mono 16-bit WAV to `POST /transcribe` with `Authorization: Bearer <token>`, and read back `{"text": "..."}`.

The phone also has to be on the tailnet.

## Credits

Private Flow, meaning the Android app, the bridge, pairing and the whisper.cpp and Voxtype engines, is by [David Guttman](https://github.com/davidguttman/private-flow). The Qwen3-ASR engine, text clean-up and the Mac app were added in this fork. They're offered back to the upstream project under its license, AGPL-3.0 (see `LICENSE`).
