# Working on pebble-macos

- Read `docs/SAFETY.md` and `docs/PROTOCOL.md` first. They win over convenience.
  A protocol change needs a change on pebble's side too: say so, don't just do it.
- `PebbleKit`: address, login, event streams and chats of pebble, for both apps, no UI.
  `PebbleProtocol`: wire types. `PebbleControl`: rules, screen and input, no UI.
  `PebbleApp`: window, menu bar, settings, connection, and in `Entries` calendar and
  reminders: `EntryService` holds the rules, `EventKitStore` only does.
- `swift build && swift test` before each commit. Swift 6 concurrency, no
  warnings. Keep decision logic free of macOS calls so it can be tested.
- Never run a remote install script or add a binary without asking the person.
- This repo is public: no names, addresses, hostnames or tokens in it.
- Work on a branch and open a pull request. Merging is up to the person.
- Search the vault (`kb_search`, repos `pebble-macos` and `pebble`) before digging.
- After a merged change update its note there (`kb_write`: same title, whole body, with the commit).
- Never in a note: secrets, open weaknesses, private data.
