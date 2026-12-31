# Who approves what

This is about **computer use only**: an agent using apps on this Mac. Every other
approval in pebble (commands, files, web, calendar and so on) keeps pebble's
ordinary approve button, also in the window of this app.

Two sides judge every action: pebble (its rules and its judge model) and this
app. **The stricter one wins**, and neither can lower what the other said.

| Level | Examples | What happens |
|---|---|---|
| look | reading a window of an allowed app | nothing to approve |
| routine | what is known to be harmless: clicking a tab, back, search or a list row, typing into a note, scrolling | runs by itself if the app is set to **on its own** and pebble's judge is confident it is harmless; otherwise approved in the chat |
| sensitive | sending, buying, deleting, sharing, signing in, a dialog that asks to confirm, anything the app cannot place | **Touch ID on the Mac, every time** |
| never | the blocked apps, reaching outside the app | refused |

**Allowing an app** also takes Touch ID: once, always, or no. "On its own" is a
separate choice per app, off by default and confirmed with Touch ID: for one chat
when the Mac asks, or for good in Settings. Stop ends both: after
switching on again the one in Settings takes a touch, the one for a chat is gone.

## The app list in Settings

Settings has a list of apps, so they can be set up before an agent asks:

| Setting | Meaning |
|---|---|
| Ask | the start for every app: the Mac asks the first time a chat wants it |
| Allowed | chats may look at it and use it; routine steps are approved in the chat |
| Allowed, on its own | routine steps run by themselves |
| Never | refused without asking |

- Apps are added from the installed ones, with name and icon, or by "Always" when
  the Mac asks. Several can be added at once with one touch.
- Giving more access takes Touch ID. Taking it away does not, and works at once,
  also for a running action.
- Apps that can never be used are shown greyed out, with the reason.
- An entry holds the bundle id and who signed the app. If another app shows up
  under the same id, it is asked about again. For a running app the process is
  checked, not the file. An app that is signed for this Mac only, for several
  kinds of processor, may be asked about each time.
  Only a touch accepts a new signer. An app without one can only be allowed once.
- **After a start** of the app, after Stop, after switching computer use on and
  after a change of the address, the saved "Allowed" and "on its own" do not
  count yet: another program could have written them into the file. The first
  request shows them in one window, with the address, and one touch confirms
  them all. It lists only apps that are still signed by the same. "On" by itself
  takes that touch too when it was on at the start, also with nothing saved.
  After a no or no answer the Mac asks about each app, and does not list the
  installed ones until something was confirmed. "Never", Stop
  and "off" always count. Who never uses computer use is never asked.
- Each entry shows when it was last used. The list stays on this Mac: pebble can
  neither read nor change it. It gets the names of the apps that can be used at
  all, without the setting, and learns the answer for the app it asks for.
- Sensitive actions take Touch ID in every app on the list.

## Touch ID

- The app shows what will happen in its own words, from what it sees itself: the
  app, the window, the button and the text. Text from pebble or the model is
  marked as such and never fills the title.
- One touch approves one action. The approval is bound to the request, the
  `capture_id` and the element, and is gone after 60 seconds or when the window
  changed. The action is judged again right before it runs.
- Without a Touch ID sensor (or with the lid closed) macOS offers Apple Watch or
  the login password. No answer means no.
- After a "no" or no answer, sensitive actions in that app are refused without
  asking for 2 minutes, whichever chat they come from, so nobody is worn down
  into a "yes".
- A touch on the Mac replaces the approval in the chat, so nobody is asked twice.
- Away from the Mac nothing sensitive can be approved. It waits, then ends as
  `denied`. The iPhone app has pebble's ordinary approve button and no Face ID:
  it answers what is approved in the chat, not what takes Touch ID on the Mac.

## How the level is worked out

Routine is only what the app knows to be harmless. **Everything else is
sensitive**, also a button with a name it does not know, or without one.

- **Harmless:** tabs, rows of a list, menus and boxes that open, scrolling, text
  fields, and buttons with names such as Back, Search, Cancel or New Note. In a
  dialog only Cancel and the like, and Close only if there is
  no other button but Help.
- **Sensitive by name**, wherever it stands: sending, buying, deleting, sharing,
  signing in, allowing, archiving, blocking, ejecting, shutting down and so on. The names are known in English and Japanese.
- **Shortcuts** go by the name of their menu entry, whatever the keys: an entry
  with an unknown name is sensitive.
- **Losing text:** a change while more than 10 characters are marked is
  sensitive, also when the app does not say how many. Typing into a field of one
  line that does not have the keyboard yet replaces all of it.
- **Keys:** moving, copying, undo and typing in a text field are routine. Return
  is sensitive except in a search field and in Notes and TextEdit, since
  messengers send on it. So is a line break that goes out as a key.
  Deleting a word or a line at once (alt+delete, cmd+delete, ctrl+k) is routine
  only in Notes and TextEdit, and never `auto`.
- **Pasting** is sensitive: the app does not know what the clipboard holds.
- **Finder:** opening something is sensitive, it can start any app. So are undo
  and redo, which move and delete files. In Notes and TextEdit undo is routine.
- **Calculator:** its digits and other keys are routine, too.
- Characters that stand for keys, such as delete or escape, are refused in text.

## Auto

A chat on Auto runs a small part of what is routine without asking, in apps that
are allowed. `check` calls it `auto`:

- opening an app that is Allowed or On its own in Settings
- scrolling, everywhere
- a click into a text by ref, and in a text the arrow keys, home, end, page up and down
- tabs, and buttons and menu entries named Back, Search, Find, Zoom or Actual Size
- Calculator: its buttons, digits, return and delete
- Notes and TextEdit: typing while nothing is marked

In an app that was allowed once the steps can be `auto`, opening it cannot.

Never in a dialog, or in a window that shows a web page, as Electron apps do. All
else that is routine is asked in the chat: rows of lists, menus, saving, escape,
return in a search field, opening an app that is not on the list. So are arrow keys on sliders, radio buttons,
pop-ups and steppers.

## Limits

Names decide, and an app or web page can give a dangerous button a harmless one,
such as Back. A web page can also call anything a text field, and a click into one
is routine. That is why "on its own" is per app and off by default. In other
languages than English and Japanese nearly every button takes a touch.
