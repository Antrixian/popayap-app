# PopaYap v1 specification

Version: draft 2, 2026-12-01
Status: decisions in section 12 confirmed

## 1. Goal

PopaYap is a free desktop app for families and small groups. It sends direct messages (DMs) with attachments between computers on the same Wi-Fi. Messages and files never leave the local network. The only internet use is an optional check for app updates (section 12).

## 2. Scope

### 2.1 In scope (v1)

1. Platforms: Windows 10/11 and macOS (Apple Silicon and Intel).
2. Network: devices on the same local network (Wi-Fi or Ethernet, same subnet).
3. Peer to peer: each app connects directly to the other app.
4. DMs: text messages, links (clickable), and attachments of any type and any size.
5. One chat thread per paired device, with history stored on each device.
6. Items for an offline device wait on the sender and go when the device is online again. The receiver accepts each file offer.
7. Free-space check on the receiver before each transfer.
8. Multiple files transfer one at a time, in the order the sender chose them.
9. Encryption of all traffic, with device keys pinned at pairing.

### 2.2 Out of scope (v1)

1. Android and iOS (planned later; the stack supports them).
2. Different networks or internet transfer (planned later; see section 10).
3. Store-and-forward through a server.
4. Group chats.
5. Message edit, delete-for-everyone, reactions.
6. One person with several devices as one contact. In v1, one contact is one device.

## 3. Technology stack

1. Language and UI: Flutter (Dart), one codebase for Windows and macOS. The same code can later build for Android and iOS.
2. Local database: SQLite (through the `drift` package).
3. Network: Dart `dart:io` sockets, UDP multicast, and HTTPS with mutual TLS.
4. Builds: GitHub Actions with Windows and macOS runners. A macOS app must be built on a Mac, so CI does this.
5. Precedent: LocalSend uses Flutter for the same platforms and the same LAN discovery method. It works in production on millions of devices. Its conditions match ours for discovery and transfer, not for chat.

## 4. Device identity and pairing

1. On first start, the app makes a key pair (ECDSA P-256) and a self-signed TLS certificate. The app keeps the private key in the OS secure store (Windows DPAPI, macOS Keychain).
2. Device ID = SHA-256 fingerprint of the certificate.
3. The user sets a display name (for example, "Mama laptop").
4. Pairing flow:
   1. User A selects an unpaired device B in the "Nearby" list and clicks "Pair".
   2. B shows a pairing request. Both screens show the same 6-digit code. The code is computed from both fingerprints, so a device in the middle gives a different code.
   3. Both users confirm that the codes match.
   4. Each device stores the other device's fingerprint as "paired".
5. After pairing, each device accepts a connection only if the peer certificate matches a stored fingerprint (mutual TLS). Unpaired devices can only send a pairing request.
6. A user can unpair a device. This deletes the pinned fingerprint and keeps or deletes chat history (user choice).

## 5. Discovery

1. Each app sends a UDP announce on port 47800 at start and every 30 seconds: to multicast group 224.0.0.167, to the broadcast address 255.255.255.255, and by unicast to the last known address of each paired device. LocalSend uses port 53317, so we use a different port to avoid a conflict.
2. Announce content: protocol version, device ID, display name, HTTPS port, OS type.
3. A device that receives an announce replies directly to the sender, so both sides see each other.
4. Presence check (1.4.4): every 15 seconds, each paired device not seen in the last 30 seconds gets a signed HTTPS `POST /v1/ping` at its last known address. A pinned answer marks it online, and the receiver marks the sender online too. Many Wi-Fi routers drop multicast, so presence must not depend on it.
4.1 Fallback: if a paired device stays unreachable, the app scans the local /24 subnet with an HTTPS request to a status endpoint, at most every 10 minutes. This finds a device that got a new IP address.
5. Fallback 2: the user can add a device by IP address.
6. Engine resilience (1.4.5): socket and server errors are handled, the HTTPS server reopens itself (and moves back to port 47801 when free), and uncaught engine errors go to `engine-errors.log` in the data folder instead of stopping the engine. If the engine stops anyway, the app shows a red bar.
6. A paired device shows as "online" if an announce, a request or a successful request to it happened in the last 90 seconds, else "offline".

## 6. Messaging

1. Transport: HTTPS POST to the peer, mutual TLS.
2. Each message has: message ID (UUID), sender device ID, timestamp, type (text, file), body.
3. The receiver stores the message and returns an acknowledgement. The sender marks the message "delivered".
4. If the receiver is offline, the send fails and the message shows "not sent" with a "retry" button. No queue in v1.
5. Links in text are detected and clickable.

## 7. File transfer

1. The sender selects one or more files (file picker, or drag and drop). The order of selection is the transfer order.
2. Offer: the sender sends an offer with the list of files in order: file ID, name, size, MIME type.
3. Free-space check: the receiver checks free space on the volume of its download folder.
   1. Required = sum of file sizes + safety margin (the larger of 500 MB or 2 % of the volume).
   2. If free space is less than required, the receiver rejects the offer with reason "insufficient space", required bytes, and free bytes. The sender shows: "Not enough space on {device}. Needs X GB, has Y GB."
4. Accept: the receiver user must accept every offer, also from paired devices.
   1. The receiver shows a prompt: sender name, number of files, total size, and the file names in order.
   2. Buttons: "Accept", "Decline". The sender sees "Waiting for {device} to accept".
   3. If nobody answers in 10 minutes, the offer expires and the sender sees "Not accepted".
   4. The free-space check (item 3) runs before the prompt, so the user never accepts a transfer that cannot fit.
   5. Text messages need no acceptance.
5. Transfer: files go one at a time in offer order. Each file streams to `{name}.part` and is renamed when complete.
6. Integrity: the sender computes SHA-256 while it streams. The receiver computes it while it writes and compares at the end. On mismatch, the file is deleted and the transfer is marked "failed".
7. Resume: if a connection drops, the sender asks for the current size of the `.part` file and continues from that byte offset. This is important for very large files.
8. Progress: both sides show progress per file and for the whole set, with speed and time left.
9. Cancel: either side can cancel. Completed files stay. The `.part` file of the current file is deleted.
10. Disk full during transfer (another app used the space): the receiver stops, reports "insufficient space", and keeps the `.part` file for resume.
11. Save location: `Downloads/PopaYap/{contact name}/`. If a name exists, add " (1)", " (2)", and so on.
12. Images and videos show a thumbnail in the chat after transfer.

## 8. User interface

1. Left panel: list of paired devices (name, online status, last message, unread count). A "Nearby" section lists unpaired devices.
2. Right panel: chat thread with the selected device. Text input, attach button, drag-and-drop area.
3. Attachments in the chat show name, size, progress, and "Open" and "Show in folder" buttons.
4. System notification for new messages when the window is not in focus.
5. The app can run in the system tray (Windows) or menu bar (macOS) so it receives messages when its window is closed.
6. Settings: display name, download folder, start at login, unpair devices.

## 9. Installation and OS issues

1. Windows: Inno Setup installer, one install for all Windows accounts in Program Files (since 1.4.6; before, one install per account). Setup and each update need an administrator (UAC prompt). Setup adds a firewall rule for private networks. The first start in each account removes that account's old copy. Each account has its own data in %APPDATA%, so each account is its own device for contacts.
   1. Two signed-in accounts can run PopaYap at the same time. The first uses port 47801, the second any free port. Announces and each signed request (header `x-py-port`) tell the other device the port.
   2. An update ends PopaYap in all signed-in accounts, because Windows does not let setup replace files in use.
   3. Without a code-signing certificate, Windows SmartScreen shows a warning on first install.
2. macOS: DMG. Without an Apple Developer account (about USD 99 per year), Gatekeeper blocks the first start. The user opens it with right-click, "Open". macOS also asks for "Local Network" permission.
3. The router must allow devices to talk to each other. "Client isolation" or a guest network blocks the app.

## 10. Future internet mode (design constraint for v1)

1. The code keeps the transport behind one interface, so a later transport (for example, a relay server or a WebRTC connection) can replace the LAN transport without a change to chat or transfer logic.
2. The pairing keys from section 4 stay valid for internet mode, so messages stay end-to-end encrypted through a relay.

## 11. Acceptance tests (v1)

1. Two computers (one Windows, one Mac) on the same Wi-Fi find each other within 10 seconds of start.
2. Pairing shows the same code on both screens. A third device cannot connect without pairing.
3. A text message arrives within 1 second.
4. Five files sent together arrive in the order chosen.
5. A 20 GB file transfers and its SHA-256 matches.
6. A transfer larger than the receiver's free space is rejected before any byte is sent, with a clear message on the sender.
7. If Wi-Fi drops during a large transfer, the transfer resumes from the last byte when Wi-Fi returns.
8. Chat history stays after app restart.

## 12. Decisions (2026-12-01)

1. File offers: ask the receiver every time (section 7.4). Reason: a sender can offer large files that the receiver does not want.
2. Code signing: not in v1. A warning on first install is acceptable.
3. Target devices for v1 testing:
   1. An Apple Silicon Mac with a current macOS.
   2. A Windows 10 (x64) laptop.
4. Build targets: macOS arm64 (Intel build optional) and Windows x64.
5. Distribution: free download for anyone from the public GitHub repository (Releases page). Open source, MIT license.
6. Updates: the app checks GitHub Releases for a newer version (on by default, switch in Settings). The user selects "Update and restart". The app downloads the zip for its system, checks its SHA-256 against SHA256SUMS.txt in the same release, replaces its own files, and opens again. Chats, contacts and settings stay, because they live in the OS app-data folder.
7. Background running: closing the window keeps PopaYap in the menu bar (macOS) or tray (Windows). It starts at sign-in by default (switch in Settings).
