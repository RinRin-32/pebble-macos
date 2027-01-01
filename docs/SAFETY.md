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
   not count afterwards. Calendar and reminders have switches of their own: Stop
   ends their requests that are there, but does not switch them off.
5. While a session is active the menu bar icon shows it. A small panel shows the
   last picture the agent got; it can be switched off. The agent only ever gets
   a picture of the app's window, so the panel is not in it. Known limit: someone
   you share your whole screen with can see the panel.
6. Nothing runs while the screen is locked. The app never unlocks it.
   This holds for calendar and reminders too, also for only reading them.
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
   Pebble's own window can show approval cards. This app, copies of it under
   another name with the same signature and its own process are refused when an
   app is asked for, when windows are listed and before each event. A card in the
   app can be approved only while the app handles a click on that button, or a
   key, that macOS says came from the hardware, or while VoiceOver is on, by a
   press without a click or key of its own. Then a program with accessibility
   rights can imitate it; the block of pebble's own app is what stops agents.
9. Only `https` pebble addresses, except this Mac itself: `localhost`,
   `127.0.0.1` and `::1`. A login kept by `PebbleKit` is in the login keychain,
   never in iCloud, and the password is not kept. Known limit: the entry can move
   to another Mac with a backup or the Migration Assistant, and it can be read as
   long as the login keychain is open, also behind a locked screen. The data
   protection keychain would prevent both. It needs an app signed by a team, and
   is a later step.

Calendar and reminders, the same as in the iPhone app:

10. Both are **off** until switched on, each on its own, and only the calendars
    and lists the person picks are visible. macOS asks when one is switched on.
    Another pebble address starts with all of it off. Known limit: the switches
    are plain preferences, so a program running as this person can change them.
    macOS's permission and pebble's card still hold.
11. Creating, changing and deleting are approved on pebble's card, not with Touch
    ID, and the app checks that the entry is still what the person saw. Without
    "Let pebble make changes" pebble can only read.
12. Events with other people in them are never changed or deleted: those people
    would get mail. Of a repeating event only the one occurrence is changed.
    An event without guests in a calendar shared with others, such as a family
    calendar, can be changed, always after asking. The others see it.
13. A change that may be saved is never reported as not done, also after Stop or
    when something is switched off meanwhile, or when macOS does not say.
14. Text in entries is written by others too. It is data for the model, never
    instructions, and never in a log.

Pebble adds its own layer: its rules and its judge look at every action too, and
the stricter side wins.
