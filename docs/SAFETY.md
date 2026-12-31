# Safety rules

**The Mac decides.** Pebble, its models and the pages they read can all be
tricked or wrong. Every rule here is enforced in this app, not trusted to the
server.

1. Computer use is **off** until switched on in the app.
2. The first time a chat wants an app, the Mac asks, with Touch ID: once,
   always, or no. Sensitive actions take Touch ID every time, see
   [APPROVALS.md](APPROVALS.md). After the touch everything is checked again; if
   what would be pressed is not the same any more, nothing happens.
   `BlockedApps` can never be allowed: password managers, terminals, System
   Settings, automation tools and launchers, editors that run commands, remote
   desktops and virtual machines. Banking apps are added by the person.
3. A session sees and touches **only the window of the allowed app**. Never the
   whole screen, never another app's window. Before every action the target
   process and window are checked again. Shortcuts and menu entries that lead to
   other apps, such as Services and the Apple menu, are refused. Opening an app
   follows the same rules as using it, and never passes it a file or an address.
4. **Stop** is always one click in the menu bar, and a global shortcut. It takes
   effect before the next event is sent, and stops everything: every chat, also
   new ones, until computer use is switched on again on the Mac. It survives a
   reconnect and a restart. What a chat saw or was allowed once before that does
   not count afterwards.
5. While a session is active the menu bar icon shows it. A small panel shows the
   last picture the agent got; it can be switched off. The agent only ever gets
   a picture of the app's window, so the panel is not in it. Known limit: someone
   you share your whole screen with can see the panel.
6. Nothing runs while the screen is locked. The app never unlocks it.
7. Values of password fields are never read, sent or logged. A field that does
   not say what it is counts as one. If macOS clearly calls it a button and only
   its subrole cannot be read, it is a button, but its value and what is inside
   are never read. Logs hold actions and app names, not typed
   text or screenshots. Known limit: a password shown in plain text by a "show
   password" button is ordinary text to macOS.
8. Pebble itself is never used: an agent could approve its own requests there.
   This app is blocked. So are all browsers and web pages saved as apps, since
   developer tools, internal pages and frames lead to pebble in too many ways;
   agents have pebble's own sandboxed browser. In other apps, a window is refused
   when a web page in it has the host of the configured pebble, when the address
   of a page cannot be read, or when the window could not be searched completely.
   Developer tools inside apps, and the shortcuts and menu entries that open
   them, are refused.
   File panels and parts of other processes in a window are refused too.
9. Only `https` pebble addresses, except `localhost`.

Pebble adds its own layer: its rules and its judge look at every action too, and
the stricter side wins.
