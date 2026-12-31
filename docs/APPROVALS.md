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
separate choice per app, off by default, confirmed with Touch ID, and ends with
the chat or with Stop.

## Touch ID

- The app shows what will happen in its own words, from what it sees itself: the
  app, the window, the button and the text. Text from pebble or the model is
  marked as such and never fills the title.
- One touch approves one action. The approval is bound to the request, the
  `capture_id` and the element, and is gone after 60 seconds or when the window
  changed. The action is judged again right before it runs.
- Without a Touch ID sensor (or with the lid closed) macOS offers Apple Watch or
  the login password. No answer means no.
- A touch on the Mac replaces the approval in the chat, so nobody is asked twice.
- Away from the Mac nothing sensitive can be approved. It waits, then ends as
  `denied`. The iPhone app has pebble's ordinary approve button and no Face ID:
  it answers what is approved in the chat, not what takes Touch ID on the Mac.

## Limits

The level is worked out from labels, roles, keys and the kind of window, in the
languages the app knows. A page or app can label a dangerous button harmlessly.
That is why "on its own" is per app and off by default.
