# Safety rules

**The Mac decides.** Pebble, its models and the pages they read can all be
tricked or wrong. Every rule here is enforced in this app, not trusted to the
server.

1. Computer use is **off** until switched on in the app.
2. The first time a chat wants an app, the Mac asks, with Touch ID: once,
   always, or no. Sensitive actions take Touch ID every time, see
   [APPROVALS.md](APPROVALS.md).
   `BlockedApps` can never be allowed: password managers, terminals, System
   Settings, automation tools. Banking apps are added by the person.
3. A session sees and touches **only the window of the allowed app**. Never the
   whole screen, never another app's window. Before every action the target
   process and window are checked again.
4. **Stop** is always one click in the menu bar, and a global shortcut. It takes
   effect before the next event is sent, and holds until undone on the Mac.
5. While a session is active the menu bar icon shows it.
6. Nothing runs while the screen is locked. The app never unlocks it.
7. Values of password fields are never read, sent or logged. Logs hold actions
   and app names, not typed text or screenshots.
8. Pebble itself is never used: not this app, and no window whose web page has
   the host of the configured pebble. An agent could approve its own requests
   there. A browser window whose page address cannot be read is refused too.
9. Only `https` pebble addresses, except `localhost`.

Pebble adds its own layer: its rules and its judge look at every action too, and
the stricter side wins.
