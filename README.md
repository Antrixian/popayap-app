<p align="center"><img src="docs/images/logo-160.png" width="128" alt="PopaYap logo"></p>

# PopaYap

**Free, private messages and file sharing between computers on the same Wi-Fi.**
No account, no cloud, no size limit. For Windows and macOS.

PopaYap sends chat messages, links, photos, videos and files of any size directly from one computer to another on your home or office network. Nothing goes through a server.

## Features

- **Direct and private.** Computers talk to each other on your local network. Traffic is encrypted, and each computer is paired once with a 6-digit code that both people check.
- **Any file, any size, whole folders.** Drag in files or folders, or paste a screenshot with Ctrl+V / Cmd+V. Folders arrive with their structure. Files transfer in the order you chose them. The receiver's free space is checked first. If the Wi-Fi drops, the transfer continues where it stopped.
- **You decide what comes in.** Every file offer needs your "Accept" before any byte is sent, unless you allow a trusted contact to send small files without asking.
- **Works when the other computer is off.** Messages and files wait on your computer and go when the other computer is back.
- **Emojis, reactions and replies.** An emoji picker, reactions on any message, replies that quote the message, and "Seen" ticks. Search a chat with Ctrl+F / Cmd+F.
- **Stays out of the way.** Runs in the menu bar (macOS) or system tray (Windows), with notification popups and sounds for new messages and files.
- **Updates itself.** When a new version is out, PopaYap offers to update and restart. Your chats stay.

## Download

Get the newest version from the [Releases page](../../releases/latest):

| Computer | File |
|----------|------|
| Windows 10 or 11 (64-bit) | `PopaYap-windows-setup.exe` (installer, recommended) or `PopaYap-windows-x64.zip` |
| macOS (Apple Silicon or Intel) | `PopaYap-macos.zip` |

## Install

PopaYap is free and is not signed with a paid developer certificate, so your computer warns you the first time.

**macOS**
1. Unzip the file and move `PopaYap.app` to the Applications folder.
2. Open PopaYap. If macOS says it cannot check the app, open System Settings, Privacy & Security, and select "Open Anyway".
3. When macOS asks to find devices on the local network, select "Allow".

**Windows**
1. Run `PopaYap-windows-setup.exe`. If SmartScreen shows "Windows protected your PC", select "More info", then "Run anyway". Windows then asks for permission ("Unknown publisher"): select "Yes". A standard account needs the password of an administrator. PopaYap installs once for all accounts on the computer and is in the Start menu of each account. It also allows itself in Windows Firewall on private networks.
2. Or, without installing: unzip `PopaYap-windows-x64.zip` into a folder in your user folder and double-click `popayap.exe`. Notification popups may not show for the zip version.
3. If the firewall asks (zip version), allow access on **private** networks. Your Wi-Fi must be set to "Private" in Windows network settings.

**More than one Windows account on a computer**
1. Each account is its own PopaYap user, with its own name, contacts and chats. Open PopaYap once in each account and pair it.
2. An update in one account updates PopaYap for all accounts. If another account is signed in at that moment, its PopaYap closes. Open it again there.

## Use

1. Install PopaYap on two computers on the same Wi-Fi and give each a name.
2. Each computer shows the other under "Nearby". Select "Pair" and check that both screens show the same code.
3. Chat, or drag files into the chat.

If the computers do not see each other, select "Scan", or use "Add by IP". Some routers block devices from talking to each other ("client isolation" or "AP isolation"). Guest networks often do this.

## Privacy

- Messages and files go only to the computers you paired with. There is no PopaYap server.
- Chats are stored only on your computers.
- PopaYap collects no analytics.
- The only internet request is the update check, which asks GitHub for the newest release. You can turn it off in Settings.

## Build from source

Flutter 3.50.1.

```
flutter test
flutter run -d macos      # or -d windows
```

Two copies on one computer (for development): set `POPAYAP_DATA_DIR` and `POPAYAP_HTTP_PORT` differently for each, then use "Add by IP" with `127.0.0.1:<port>`.

Code layout: `lib/core/` is the network engine (`node.dart` is the protocol, `engine.dart` runs it in a background isolate). `lib/ui/` is the Flutter interface. Design notes: [docs/SPEC.md](docs/SPEC.md). Manual test checklist: [docs/TESTING.md](docs/TESTING.md).

## Releasing

Set the version in `pubspec.yaml` (for example `1.0.1`) on `main`. Then open the Actions tab, select the "build" workflow, select "Run workflow", tick "publish" and run it. GitHub Actions builds both apps and publishes release `v1.0.1` with `SHA256SUMS.txt`. Installed apps find it with their update check. Pushing a tag `v1.0.1` does the same.

## License

[MIT](LICENSE)

On Windows, PopaYap draws emojis with the Twemoji Mozilla font. Emoji graphics by [Twemoji](https://github.com/jdecked/twemoji), licensed CC-BY 4.0. See [assets/fonts/TWEMOJI-LICENSE.md](assets/fonts/TWEMOJI-LICENSE.md).
