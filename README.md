# pebble for macOS

A Mac app for [pebble](https://github.com/RinRin-32/pebble): your pebble in its
own window, and, when you switch it on, an agent that can use the Mac apps you
allow, and see the calendars and reminders you pick.

**Early work.**

## Build

```bash
scripts/bundle.sh        # makes dist/pebble.app, does not install it
```

Needs macOS 14 and Xcode 16 or newer. The app is signed ad hoc, and macOS then
forgets its permissions with every build. To keep them, sign with your own
certificate (`security find-identity -v -p codesigning` lists them):

```bash
PEBBLE_SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh
```

## Use

1. Enter the address of your pebble and log in on its page.
2. Computer use is off. Switch it on in Settings, and grant Accessibility and
   Screen Recording there. If System Settings shows them as on and pebble does
   not, they count for another build: remove pebble there with "−", add it again
   with "+", then quit and open pebble.
3. The Mac asks before a chat uses an app for the first time, and confirms with
   Touch ID. Settings has a list to set apps up before. Sending, buying, deleting
   and the like take Touch ID every time: [who approves what](docs/APPROVALS.md).
4. While a chat uses the Mac, the menu bar shows a red **Stop**. ⌃⌥⌘ and the
   period key does the same from anywhere. Stop holds for every chat until you
   switch computer use on again.
5. Calendar and Reminders have switches of their own in Settings, off at first.
   Pick what pebble may see, and whether it may make changes. It asks in the chat
   before each one.

## More

- [How it talks to pebble](docs/PROTOCOL.md)
- [Safety rules](docs/SAFETY.md)
- [Testing](docs/TESTING.md)

Licensed under [Apache-2.0](LICENSE). Inside are Apple's
[swift-markdown](https://github.com/swiftlang/swift-markdown) (Apache-2.0) and
[swift-cmark](https://github.com/swiftlang/swift-cmark) (BSD-2-Clause and others).
