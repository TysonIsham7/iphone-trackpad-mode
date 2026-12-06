# Trackpad Mode

An iPhone becomes a blind, full-screen trackpad for a Mac. The cursor stays on the Mac. The phone is black glass: a small mode rail, and nothing else, while you are pointing or typing.

This is a first prototype. It is not a Bluetooth keyboard, and it does not show the Mac's screen.

## What v0 does

- Sign-in page that lists Macs, shows the Mac's name, and checks a 6-digit code on the phone. The code is not sent.
- Trackpad mode: one-finger move, tap to click, tap-then-drag, two-finger tap for right-click, two-finger pixel scroll, three-finger swipes (Mission Control, App Exposé, spaces).
- Raw touch samples, including coalesced and predicted touches, plus a speed-based acceleration curve.
- The pointer stops when a finger hits the glass edge, with a soft haptic. A swipe in from the left, right, or top edge, or a hold there of about 400 ms, leaves trackpad mode. A second haptic confirms the exit.
- After that exit, a short sheet: Keyboard, Switch Mac, Quit.
- Keyboard mode: the system keyboard, and basic hardware-key passthrough (arrows, Escape, modifiers).
- A tiny rail that switches Home, Keyboard, and Trackpad. It sits on the leading edge in portrait and along the top in landscape.
- A menu-bar helper on the Mac that injects relative cursor moves, clicks, scrolling, and key events with `CGEvent`.
- Discovery with Bonjour. Input is a small UDP datagram, sealed with AES-GCM after pairing.
- A custom Bluetooth GATT link with the same sealed packets, for when Wi-Fi is down.
- The paired key is stored in the Keychain on both sides, so the next connection does not ask for the code.
- A debug button that tries to publish the system HID service and shows the exact result.

## What v0 does not do

- No screen view, and no Screen Sharing.
- No HID dongle. iPad and Vision Pro need a real HID device to move the system pointer. Bluetooth here talks to the helper, so it does not replace that.
- Nothing at the Mac login window. The helper has to be running in a logged-in session.
- The bottom edge is not an exit. Swipe up from the bottom goes Home, and a sideways swipe along the bottom bar switches apps. Those gestures are left to iOS.
- Quit on the phone disconnects and returns to sign-in. iOS does not let this app terminate itself. Leave the app with the system gesture.
- Keyboard mode is the keyboard only. It does not keep a trackpad strip above the keys.
- Characters are mapped as a US keyboard. Anything else is sent as Unicode text. This will be wrong for other layouts until the helper learns the Mac's layout.

## Architecture

```
iPhone                         Mac menu-bar helper
------                         -------------------
touches / keys
  -> gesture decisions
  -> acceleration
  -> seal (AES-GCM)  ---------->  open, then CGEvent
       ^                        (move, click, scroll, key)
       | UDP (Bonjour or a typed address) or custom GATT
```

Shared code in `Shared/` is the packet format, the pairing handshake, the acceleration curve, and the gesture decisions. `ios/` is the phone app. `mac/` is the helper. The Xcode project compiles the shared files into both apps. CryptoKit is used on Apple. Tests link swift-crypto so the same code runs on Linux.

### Transport

`InputLink` is the seam. Three choices sit behind it:

- **Local network (default).** `NWBrowser` / `NWListener` with Bonjour service `_glasstap._udp`, UDP port **49710**. This is the path aimed at the latency budget. Peer-to-peer Wi-Fi is enabled so two devices in the same room can see each other.
- **Address.** Same packets, sent to a host and port you type. A Tailscale address works here if both devices are on that network. The app does not embed a Tailscale client.
- **Bluetooth.** A custom GATT service. The phone is the peripheral and the helper is the central. Writes are without response, split to the largest size the stack reports (and the phone falls back if a large write is refused). This is not the HID service, so it still needs the helper, and it does not work before login.

Network.framework TLS-PSK was the other candidate. It is a poor fit here: a 6-digit PSK can be guessed offline from a TLS handshake, and a TLS session does not carry over a GATT write. The datagrams are sealed instead, so UDP and Bluetooth use one format.

### Encryption

1. The phone offers a handshake. On iOS 26 and macOS 26 the offer carries an X-Wing public key (`XWingMLKEM768X25519`, ML-KEM-768 combined with X25519) and an X25519 public key. On an older OS it carries the X25519 key only. CryptoKit does this on Apple. Tests use the same API from swift-crypto.
2. The Mac picks the mode. If both sides advertise X-Wing, the Mac encapsulates to that public key and the phone decapsulates. The shared secret is the X-Wing secret. If either side does not advertise X-Wing, both use the X25519 keys. A side that advertised X-Wing will not finish the handshake on X25519 with a peer that also advertised it.
3. Both derive a 6-digit short authentication string from the shared secret and a transcript, with HKDF-SHA256. The transcript is labeled `trackpad-xwing-v1` or `trackpad-x25519-v1` and binds the public keys, the X-Wing ciphertext when that mode is used, and the two identities. The Mac shows the digits. The person types them on the phone. The digits are compared locally and are not a field in any packet.
4. Each side then sends a 16-byte HMAC over that transcript. A mismatched code, or a substituted key, fails this check.
5. Pointer and key packets are AES-GCM with an 8-byte counter in the nonce. Replays and tampered packets are dropped. The two directions use different keys, so a phone packet cannot be reflected at the phone.
6. A 32-byte long-term key from that handshake is stored in the Keychain (`app.trackpadmode.link`). The next connection does a fresh exchange in the same mode, authenticated by that key, and does not ask for the code. Session keys are not written to disk, so a later theft of the Keychain key does not decrypt an old capture.

Hello packets (the device name) stay in the clear so you can see which Mac you reached before trusting it. Everything after the confirm is sealed.

### Security / post-quantum status

The pairing key agreement is post-quantum only when both devices are on iOS 26 or macOS 26 (or newer) and both complete X-Wing. X-Wing is CryptoKit's `XWingMLKEM768X25519`: ML-KEM-768 combined with X25519. Session keys and the long-term key are then derived from that shared secret with HKDF-SHA256.

These parts are not post-quantum:

- The classical X25519 fallback, used when either device is on an older OS. Both sides log `pairing: classical X25519 fallback, NOT post-quantum`. If the peer's message does not advertise X-Wing, X25519 is allowed. An on-path change that removes that advertisement is not distinguished from an older OS; the 6-digit code still has to match. A message that does advertise X-Wing cannot complete on X25519.
- The 6-digit code and the HMAC that checks it. That is a short authentication string, not a signature. This handshake does not use ML-DSA or any other post-quantum signature.
- The Keychain key is 32 bytes from HKDF. The next handshake is authenticated with an HMAC under that key, which is classical.
- AES-GCM on the packets.
- The transports. Pairing and input run over UDP (Bonjour `_glasstap._udp` on port 49710, or a host and port you type) or over a custom BLE GATT service. That GATT link is the app's own packets, not Bluetooth pairing, and the link layer is not post-quantum.

Hybrid mode is unit-tested only. It has not been run on a device.

### Bluetooth and the HID question

macOS will accept a BLE HID-over-GATT device. iOS `CBPeripheralManager` is not expected to let a third-party app publish service `0x1812`. The home screen has **Check system HID (debug)**. It adds that service and tries to advertise it, then prints the state and the exact `didAdd` / advertising error (domain, code, and text). That is the check to run on a real iPhone.

The working Bluetooth path is a private service (`F3C1A8E0-5B14-4D7A-9C21-6E0B4A71D2C8`) carrying the same sealed packets. The operating system picks the connection interval; this app does not set it. Write-without-response skips the ATT acknowledgement. Expect this path to be slower than Wi-Fi, often by one connection interval (commonly 15–30 ms) plus fragmentation.

A headless Mac, an iPad, or Vision Pro still needs a real HID device. The practical bridge is a small dongle (ESP32-S3 or nRF52) that speaks ordinary BLE to the phone and presents a normal keyboard and trackpad to the computer. That firmware is not in this repo. The phone cannot take its place while `0x1812` is blocked.

### Datagrams

Little-endian. First byte `0xA7`, second byte version `1`, then a kind, flags, and a sequence number. Moves are relative and carry `dx` / `dy` in points. The phone keeps the fractional point so slow motion is not lost. Older move packets are ignored; clicks and keys are not.

Predicted samples are folded into the same frame as the real samples and corrected on the next callback. They are never stored as the finger's position.

## Pairing

1. Run the helper. The menu shows this Mac's name. The code appears when a phone starts the exchange.
2. On the phone, allow Local Network (or choose Bluetooth and allow Bluetooth). Pick the Mac. Compare the name that comes back.
3. Type the 6 digits from the Mac and tap Confirm. The phone checks them locally. If this phone has paired with that Mac before, the Keychain key is used and the code is skipped.

**New code** on the Mac drops the current handshake. It does not delete Keychain keys. Delete the keychain item `app.trackpadmode.link` on a device if you want to force a fresh code.

## Modes

The rail is the only chrome in trackpad and keyboard mode. Home is the sign-in page.

Trackpad mode dims the screen and disables auto-lock. Leaving the mode restores the brightness it found.

An edge exit opens the sheet. The rail can switch modes without that gesture.

## Edges and system gestures

Hitting a glass edge stops further motion outward and plays a soft haptic. There is no pointer fling off the edge. Scroll momentum is also skipped when the fingers lift on an edge.

Exit from trackpad mode: swipe inward from the left, right, or top band (about 12 points), or hold still in that band for about 400 ms.

The bottom band stops the pointer and plays the haptic, but it does not exit. This app never sets `preferredScreenEdgesDeferringSystemGestures`, so the home indicator and the app switcher keep the bottom edge.

If the scene leaves the active state, or the app will resign active, input stops immediately: in-flight touches are dropped, and the phone sends key-up, button-up, and a release-all so a drag or a modifier cannot stick. Input resumes only when the app is active again.

## Latency budget

Target on Wi-Fi: about **25 ms** from touch to the cursor moving. This build does not measure it. The budget the packets were shaped for:

| Stage | Time |
| --- | --- |
| Touch sampling | 4–8 ms |
| App work | under 1 ms |
| LAN UDP | 2–5 ms |
| Helper `CGEvent` post | under 1 ms |
| Mac display, next frame | 8–16 ms |

Coalesced samples in one callback are summed and sent once, so a 120 Hz stream does not become a queue of stale moves. Bluetooth is in the build and will usually land slower than Wi-Fi, because of the connection interval.

The acceleration curve stays below 1:1 under about 90 points per second, then steepens toward about 4x.

## Build and run

Requirements: Xcode 16 or newer, an iPhone on iOS 17 or newer, and a Mac on macOS 14 or newer. The project does not set a signing team and does not contain a provisioning profile. Add your own team in Xcode if a device run asks for one. Do not commit that profile.

```bash
swift test
open iPhoneTrackpadMode.xcodeproj
```

`swift test` runs the shared core (packets, pairing, the X-Wing and X25519 handshakes, AES-GCM, gestures). The apps need Xcode.

1. Open the project. Select the **MacHelper** scheme and run it on your Mac. Allow incoming connections and Bluetooth if asked. The helper listens on UDP **49710** and scans for the custom GATT service.
2. Grant **Accessibility** to Trackpad Helper (System Settings → Privacy & Security → Accessibility). The menu item says whether it is on. Without it, `CGEvent` posts do not move the cursor in other apps.
3. The helper is a menu-bar item (hand icon) and has no Dock icon. Read the Mac's name there. The 6-digit code appears after the phone starts pairing.
4. Select the **iPhoneTrackpad** scheme and run it on the iPhone. Allow **Local Network** or **Bluetooth**.
5. On the sign-in page, select the Mac, compare the name, enter the code, then switch to trackpad with the rail. A second launch with the same devices should connect from the Keychain and skip the code.
6. Optional: tap **Check system HID (debug)** on the phone's home screen and read the log. That is the `0x1812` check. Do it while you are not in a Bluetooth trackpad session.

The helper is not sandboxed and does not enable the hardened runtime, so a local run can post events after Accessibility is granted. A shipped build would need a real signing setup. That is left to whoever ships it.

Core tests only:

```bash
swift test
```

## Known limits

- The device name in the hello packet is not encrypted. The pointer and the keys are.
- Bluetooth timing depends on the system connection interval. There is no public setter for it.
- The fixed port must be free, and a firewall has to allow it.
- Bonjour between the simulator and the Mac is unreliable. Haptics do not fire in the simulator.
- A predicted move can leave the cursor a few points ahead if the app is backgrounded mid-flick. Buttons and keys are still released.
- Three-finger swipes send Control and an arrow. That matches the usual Mac shortcuts and will not match a custom keyboard setup.
- Scroll is continuous pixel scrolling. Finger-up scrolls up. If a Mac feels backwards, the sign is in `EventInjector`.
- Two devices with the same Bonjour name are listed once per resolved endpoint. The name you must confirm is the one the helper sends back after hello, not only the list label.
- The rail covers a small corner of the glass. That spot does not track.

## Open question: Bluetooth HID

Can an iOS app act as a BLE keyboard and trackpad at the same time, including at the login window where no helper is running?

The evidence still says no. CoreBluetooth's peripheral role is expected to refuse the HID service (`0x1812`). This build now tries it on demand and logs the system error so the refusal can be confirmed on a current iPhone. A custom GATT service is implemented beside that probe. It encrypts the same packets and needs the helper, so it is not a substitute for HID.

A USB or BLE HID dongle (ESP32-S3 or nRF52: the phone talks ordinary BLE, the dongle is the HID device the computer sees) remains the way to get input before login and on iPad or Vision Pro. That dongle is not built here.
