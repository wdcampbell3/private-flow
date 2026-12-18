# Private Flow

Private dictation for your **Mac and your Android phone**, transcribed on your own Mac, never in the cloud.

<p align="center">
  <img src="docs/images/mac-app.png" alt="The Mac app's menu and Settings window: custom words, replacements and text options" width="420">
  <img src="docs/images/android-app.png" alt="Text dictated on the Android phone with Private Flow" width="270">
</p>
<p align="center"><em>Left: the Mac app's menu and Settings window. Right: dictating on the phone.</em></p>

- **On the Mac:** hold **Fn**, or any key or key combination you choose, talk and let go. The text appears at your cursor, in any app.
- **On the phone:** tap the floating bubble beside any text field, in any app, and keep your own keyboard.
- **One private transcriber for both.** Your Mac turns speech into text with Qwen3-ASR, a fast, accurate speech model that runs on Apple Silicon. The phone reaches your Mac over [Tailscale](https://tailscale.com), a private network between your own devices.
- **Text that needs no fixing:** names and jargon spelled your way, filler words removed, spoken punctuation and emoji, your own shortcuts. Text dropped into the middle of a sentence fits in, with the right spaces and no stray capital or period.

## Install

You need an **Apple Silicon Mac** (M1 or later) on macOS 14 or later. The transcriber uses about 2.6 GB of memory while it runs, and the speech model takes 2.3 GB of disk. The Android phone is optional. The text clean-up rules are built for English.

1. **Install [Tailscale](https://tailscale.com/download)** on the Mac and the phone, signed into the same account.
2. **On the phone (optional):** download the `.apk` from [the latest release](https://github.com/wdcampbell3/private-flow/releases/latest) and open it. Android asks you to allow installing apps from your browser; allow it. If you have David's original Private Flow app installed, uninstall it first.
3. **On the Mac,** run:

   ```bash
   git clone https://github.com/wdcampbell3/private-flow.git
   cd private-flow
   ./mac/install.sh
   ```

   It downloads the speech model, keeps the transcriber running in the background, and installs and pairs the **Private Flow** Mac app. It also creates a signing certificate, so macOS remembers the app's permissions across updates. At the end it shows a QR code: scan it with the phone app. It needs Python 3.11 or later (`brew install python`) and the Xcode Command Line Tools (`xcode-select --install`), and tells you if either is missing.
4. **Finish on the Mac:**
   - In **System Settings → Privacy & Security**, allow Private Flow under **Microphone** and **Accessibility**, then reopen it.
   - To dictate with Fn (the default), set **Press 🌐 key to** to **Do Nothing** in **System Settings → Keyboard**. Or pick another key in the app's **Settings**.
   - Turn on **Start at Login** in the app's menu, so it's always ready.
5. **Finish on the phone:** open Private Flow and follow its setup screens.
   - If Android won't let you turn on Private Flow's accessibility service ("Restricted setting"), go to **Settings → Apps → Private Flow**, tap **⋮** at the top right, choose **Allow restricted settings**, and try again. Android does this for apps installed outside the Play Store.
   - In Android settings, set Tailscale to **Always-on VPN** and its battery use to **Unrestricted**, so it doesn't switch off overnight.

- **Update:** on the Mac, `git pull && ./mac/install.sh`. On the phone, install the newer `.apk` from the latest release over the old one.
- **Pair another phone:** choose **Pair a Phone…** in the Mac app's menu.
- **Uninstall:** `./mac/uninstall.sh`. It asks before deleting your custom words and the speech model.

No Apple Silicon Mac? The transcriber also runs with Whisper on Linux, an Intel Mac or a server; see [Set up the bridge with Whisper](docs/android-and-bridge.md#set-up-the-bridge-with-whisper-linux-intel-mac-vps).

## Using it

- **Mac:** hold **Fn** wherever you can type. To use another key, such as Right Option, or a combination like Control + Option, open **Settings → Dictation key → Change…** and press it. The menu bar icon turns red while you talk and green while it transcribes. Its menu has your recent dictations, the microphone, the icon style, **Pair a Phone…** and **Settings**.
- **Phone:** tap the bubble beside a text field, talk, then tap ✓. Or hold the bubble while you talk and let go.
- **Settings** (on the Mac) apply to both devices:
  - **Custom words:** names and jargon to spell your way, such as `NorthStar` or `n8n`. They also help the model hear them.
  - **Replacements:** say a phrase, get your text, such as "my email" → your address.
  - Switches for filler-word removal, spoken punctuation and spoken emoji.
- **Say it:** "comma", "period", "question mark", "new line", "new paragraph", "fire emoji" → 🔥.

<p align="center">
  <img src="docs/images/icon-menu.png" alt="The Icon submenu in the Mac app's menu, offering Mic Lock and Padlock" width="500">
</p>
<p align="center"><em>Pick a menu bar icon style, Mic Lock or Padlock, under <strong>Icon</strong> in the menu.</em></p>

## Private by design

- Audio goes only from your phone or Mac to your own Mac, over Tailscale's encrypted network. Nothing goes to a cloud service, and there are no analytics.
- Audio is deleted as soon as it's transcribed. Recent dictations live only in the Mac app's memory.
- The transcriber listens only on your Tailscale address. Each device pairs once and gets its own key.

## Learn more

- **[Setup guide](docs/mac-and-qwen.md):** what the installer does, every text clean-up rule, troubleshooting, and security notes.
- **[Android app and bridge reference](docs/android-and-bridge.md):** the phone app in detail, building it from source, Whisper and server setups, and tests.
- **[Roadmap](docs/roadmap.md):** ideas not built yet. There is no iPhone app; [here's why](docs/mac-and-qwen.md#an-iphone-app-would-be-separate).

## Credits and license

Private Flow is by [David Guttman](https://github.com/davidguttman/private-flow): the Android app, the bridge that transcribes, and pairing. His project serves the phone only. This fork, by [wdcampbell3](https://github.com/wdcampbell3), makes the Mac the center. It adds the Mac app, the Qwen3-ASR engine, the shared text clean-up, the one-command installer, and fitting text into the sentence around the cursor on both devices.

The phone app is David's 0.8.0 with one change: it fits dictated text into the sentence around the cursor. Its releases here are built from this repository.

Private Flow's own code, including the Android app and the transcription bridge, is licensed under the [GNU Affero General Public License, version 3 only](LICENSE) (`AGPL-3.0-only`). The Android app has a [limited exception for Google's QR scanner](app/SCANNER-EXCEPTION.md).

Third-party components retain their own licenses, including [Inter](third_party/fonts/Inter-OFL.txt) and [Literata](third_party/fonts/Literata-OFL.txt) (SIL OFL 1.1), [Nayuki's QR code generator](bridge/qrcodegen.py) (MIT), and the [Gradle wrapper](gradlew) (Apache 2.0).
