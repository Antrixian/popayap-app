# Install and test PopaYap (v0.1, desktop MVP)

Version: 2026-12-01

## 1. Install on the MacBook (macOS)

1. Unzip `PopaYap-macos.zip`. Move `PopaYap.app` to the Applications folder.
2. Open PopaYap. macOS blocks it because it is not signed with an Apple Developer ID. To allow it:
   1. Open System Settings, then Privacy & Security.
   2. Scroll down. Next to "PopaYap was blocked", select "Open Anyway". Enter your password.
   3. Alternative (Terminal): `xattr -dr com.apple.quarantine /Applications/PopaYap.app`
3. When macOS asks "Allow PopaYap to find devices on local networks?", select "Allow". Without this, the app cannot find the Windows laptop.
4. Type a name for the computer (for example "Study Mac").

## 2. Install on the Windows 10 laptop

1. Unzip `PopaYap-windows-x64.zip` to a folder, for example `C:\Users\<name>\PopaYap`. Keep all files together.
2. Double-click `popayap.exe`.
3. If Windows SmartScreen shows "Windows protected your PC", select "More info", then "Run anyway".
4. When Windows Defender Firewall asks, select "Private networks" and "Allow access". Without this, the Mac cannot send to this laptop.
5. The Wi-Fi network must be set to "Private" in Windows (Settings, Network and Internet, Wi-Fi, select the network, Network profile: Private).
6. Type a name for the computer (for example "Bedroom laptop").

## 3. Test checklist

Do the tests in this order. Write down which step fails and what the screen shows.

| # | Test | Expected result |
|---|------|-----------------|
| 1 | Open the app on both computers, on the same Wi-Fi. | Each computer shows the other in "Nearby" within about 30 seconds. If not, select "Scan". If still not, use "Add by IP" (see section 4). |
| 2 | On the Mac, select "Pair" next to the Windows laptop. | Both screens show the same 6-digit code. |
| 3 | On Windows, select "Codes match, pair". On the Mac, select "Yes, pair". | Both computers show the other under "Contacts", with a green dot. |
| 4 | Send a text with a link from each side. | It arrives in about 1 second. The link opens in the browser. |
| 5 | From Windows, send 3 files at once (select them together). | The Mac asks to accept and lists the files in the order chosen. After "Accept", the files arrive in that order. |
| 6 | Decline an offer. | The sender sees "declined". No file is saved. |
| 7 | Send one large file (several GB). During the transfer, switch Wi-Fi off on one computer for 20 seconds, then on. | The transfer shows "Connection lost. Waiting to resume..." and then continues from where it stopped. |
| 8 | Send a file larger than the free space of the receiver (or try a very large file to a nearly full disk). | The sender sees "Not enough space on ... Needs X, has Y." The receiver is not asked. |
| 9 | Close and open the app on both sides. | Chat history and pairing are still there. |
| 10 | Select "Show in folder" on a received file. | The folder `Downloads/PopaYap/<sender name>` opens with the file selected. |
| 11 | Quit PopaYap on Windows (tray icon, Quit PopaYap). On the Mac, send a text and 2 files to the laptop. | The Mac shows "Waiting for ... to come online". |
| 12 | Start PopaYap on Windows again. | The text arrives. A card "... wants to send 2 files" shows in the chat. After "Accept all", the files arrive. |
| 13 | Close the PopaYap window (X or red button). | The first time, a note explains that PopaYap keeps running. The app icon stays in the menu bar (Mac) or system tray (Windows). Messages still arrive. Click the icon to open the window. |
| 14 | Double-click popayap.exe again while it runs in the tray. | No second copy starts. The running window opens. |
| 15 | Restart a computer and sign in. | PopaYap starts by itself in the menu bar / tray (no window). Turn this off in Settings, "Start PopaYap when I sign in". |
| 16 | After a new release is published: wait about 20 seconds after opening PopaYap, or select Settings, "Check for updates". | A bar says a new version is available. "Update and restart" downloads it, PopaYap closes and opens again on the new version. Chats and contacts are still there. Settings shows the new version number. |
| 17 | Windows: run `PopaYap-windows-setup.exe`. | PopaYap is in the Start menu and opens. Chats and contacts are still there. "Apps" in Windows Settings lists PopaYap with Uninstall. |
| 18 | Hide the window on one computer (close it). From the other, send a text, then a file. | A popup shows the text, then "Wants to send ...". Clicking a popup opens that chat. With the window in front, no popup shows. |
| 19 | Send a folder that has a subfolder (folder button, or drag it in). | The receiver gets the same folder and subfolder in Downloads/PopaYap/<sender>. |
| 20 | Take a screenshot to the clipboard (Mac: Cmd+Ctrl+Shift+4, Windows: Win+Shift+S), then press Cmd+V / Ctrl+V in a chat. | The image is sent as "Pasted image <date>.png". Copying a file in Finder or Explorer and pasting sends that file. Pasting text still puts text in the message field. |
| 21 | Settings, under the paired device: set "Accept files without asking" to "Up to 10 MB". Send a small file, then a file over 10 MB. | The small file arrives without a question. The large file still asks. |
| 22 | Select the smiley button next to the message field and pick 2 emojis. Send. Then send 🫠 from the Mac to Windows. | The emojis go into the message field. A message of only 1 to 3 emojis shows large, without a bubble. On Windows 10, 🫠 shows as a picture, not a box. |
| 23 | Move the mouse over a message. Click 👍 on the bar that shows. Then click ❤️, then click your ❤️ under the message. | 👍 shows under the message on both computers, then changes to ❤️, then goes away. The ➕ button on the bar opens all emojis. |
| 24 | Move the mouse over a message and click the arrow (Reply). Type an answer and send. | The answer shows the quoted message above it, on both computers. Esc cancels a reply. |
| 25 | Send a text to the other computer while its PopaYap window is hidden or another chat is open. Then open that chat there. | The sender first sees one tick. After the chat opens on the other computer, it shows two ticks (Seen). |
| 26 | Hide the window. From the other computer, send a text. | The tray / menu-bar icon shows a dot, and its tooltip says "1 unread". Open the chat: the dot goes away. |
| 27 | Open a chat with messages from more than one day. | A line with "Today", "Yesterday" or the date shows above each day. |
| 28 | In a chat, press Ctrl+F (Windows) or Cmd+F (Mac) and type a word. | Only the messages and file names with that word show, with the word marked. Esc closes the search. |
| 29 | Windows: update from 1.4.5 in the account that has PopaYap. Select "Yes" when Windows asks. | PopaYap opens again with the same chats and contacts. "Apps" lists PopaYap once. |
| 30 | Sign in to another Windows account. Open PopaYap from the Start menu. | It asks for a name, and has no contacts. After pairing, both accounts show as separate contacts on the Mac. |
| 31 | Stay signed in to both Windows accounts (switch user). From the Mac, send a text to each. | Both texts arrive in the right account. |
| 32 | Windows: start an update and select "No" when Windows asks. | PopaYap stays open and says that the update was not installed. |

## 4. If the computers do not find each other

1. Both computers must be on the same Wi-Fi network, not a guest network.
2. Some routers block devices from talking to each other ("AP isolation" or "client isolation"). Turn it off in the router settings.
3. Use "Add by IP":
   1. On the Mac: System Settings, Wi-Fi, Details, find "IP address" (for example 192.168.1.23).
   2. On Windows: Settings, Network and Internet, Wi-Fi, select the network, find "IPv4 address".
   3. In PopaYap on the other computer, select "Add by IP" and type that address.

## 5. Known limits in this version

1. PopaYap must be running on both computers for items to move (window open, or in the menu bar / tray). Items for an offline computer wait on the sender. The sender must be running when the other computer comes online. If you delete or move a file before it is sent, that file shows "File moved, changed or deleted before it was sent."
2. On the Mac, macOS may show "Background Items Added" for PopaYap the first time. This is the "Start at login" setting.
3. No system notifications yet for new messages.
4. Folders cannot be sent directly. Zip the folder first, or select the files inside it.
5. Large files: after the last byte, both sides check the file (SHA-256). For a 20 GB file this check takes a few minutes. The bubble shows "Checking file...".
6. The private key of each computer is stored in the app data folder with file permissions, not yet in the macOS Keychain or Windows credential store (spec section 4.1). Planned for hardening.
