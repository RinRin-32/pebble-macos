# Who approves what

This is about **computer use only**: an agent using apps on this Mac. Every other
approval in pebble (commands, files, web, calendar and so on) keeps pebble's
ordinary approve button, also in the window of this app.

Two sides judge every action: pebble (its rules and its judge model) and this
app. **The stricter one wins**, and neither can lower what the other said.

| Level | Examples | What happens |
|---|---|---|
| look | reading a window of an allowed app | nothing to approve |
| routine | clicking a tab, typing into a note, scrolling | runs by itself if the app is set to **on its own** and pebble's judge is confident it is harmless; otherwise approved in the chat |
| sensitive | sending, buying, deleting, sharing, signing in, a dialog that asks to confirm, anything the app cannot place | **Touch ID on the Mac, every time** |
| never | the blocked apps, reaching outside the app | refused |

**Allowing an app** also takes Touch ID: once, always, or no. "On its own" is a
separate choice per app, off by default and confirmed with Touch ID: for one chat
when the Mac asks, or for good in Settings. Stop ends both until control is
switched on again.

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
- Each entry shows when it was last used. The list stays on this Mac: pebble can
  neither read nor change it, and only learns the answer for the app it asks for.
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
- After a "no" or no answer, sensitive actions of that chat in that app are
  refused without asking for 2 minutes, so nobody is worn down into a "yes".
- A touch on the Mac replaces the approval in the chat, so nobody is asked twice.
- Away from the Mac nothing sensitive can be approved. It waits, then ends as
  `denied`. The iPhone app has pebble's ordinary approve button and no Face ID:
  it answers what is approved in the chat, not what takes Touch ID on the Mac.

## Limits

The level is worked out from labels, roles, keys and the kind of window, in the
languages the app knows: English and Japanese. In other languages only the
kind of button and window counts. Sensitive as well, since the app cannot tell
what they do: clicks where it sees no element, buttons without a name, every
button in a dialog except Cancel and the like, return outside a text area or
search field, pasting, and opening things in the Finder. A page or app can label a dangerous button harmlessly.
That is why "on its own" is per app and off by default.
