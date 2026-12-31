# Protocol between pebble and its apps, version 1

Used by [pebble-macos](https://github.com/RinRin-32/pebble-macos) and
[pebble-ios](https://github.com/RinRin-32/pebble-ios). This file is the original.

One WebSocket, opened by the app: `wss://<pebble>/v1/api/devices/connect`.
The app sends the console login cookie of its own pebble window. A device
belongs to the user who is logged in, and only that user's chats can see it.
Text frames, one JSON object each. Unknown fields are ignored, except in the
params of calendar and reminder actions (see there); an unknown `type` or
`action` is answered with `unsupported`, never guessed.

## App to pebble

`platform` is `macos` or `ios`. `capabilities` says what the device can do now:
`computer`, `calendar`, `reminders`, `location`, `home`. Pebble offers a chat only the matching
tools, and `status` may change the list. `permissions` depends on the platform.
`enabled` is false when nothing is switched on: pebble then ignores `capabilities`.
A Mac with computer use off and the calendar on is `enabled`, without `computer`.

```json
{"type":"hello","protocol":1,"device_id":"<uuid made on first run>","name":"My Mac","app_version":"0.1.0","platform":"macos","enabled":true,"capabilities":["computer"],"permissions":{"screen":true,"accessibility":true}}
{"type":"status","enabled":false,"capabilities":[],"permissions":{"screen":true,"accessibility":true}}
{"type":"result","id":"<request id>","ok":true,"data":{}}
{"type":"result","id":"<request id>","ok":false,"error":{"code":"stale","message":"…"}}
{"type":"stopped","session":"<chat id>"}
```

`stopped` means the person pressed Stop; it is sent for each chat that was using
the device. The app then answers every computer use request of every chat with
`stopped`, and its `status` no longer has `computer`, until the person switches
computer use on again on the Mac. Calendar and reminders have switches of their
own: Stop ends their requests that are there, later ones are answered as before.

## Pebble to app

```json
{"type":"welcome","protocol":1}
{"type":"request","id":"<uuid>","session":{"id":"<chat id>","title":"…"},"action":"observe","params":{},"timeout_ms":30000}
{"type":"cancel","id":"<request id>"}
```

Requests of one device run one at a time, in order; calendar and reminder
requests of a Mac run beside those of `computer`, also one at a time. A request the app has not
finished within `timeout_ms` is answered with `timeout`. A cancelled request
is not answered. `observe` has a long `timeout_ms`, because the person may be
asked first.

## Connecting

The app sends the cookie and no `Origin` header; pebble refuses a handshake that
has one, so no web page can pose as a device. HTTP 403 means not logged in.
`hello` has to come within 10 seconds, then the app waits for `welcome`. Frames
to pebble are at most 8 MB. Frames to the app are at most 256 KB, 16 levels deep
and 5000 values: the app closes the connection over a larger one and ignores the
others. Pebble pings every 20 seconds and keeps checking the login.
The socket takes only `hello`, `status`, `result` and `stopped`: nothing sent on
it can answer an approval.

| Close code | Meaning | The app |
|---|---|---|
| `4000` | a newer connection of the same device took over | does not reconnect |
| `4001` | the login ended | reads the cookie again, then reconnects |
| `4003` | disconnected by the person in pebble | waits for the person |
| `4008` | more than 5 devices | waits for the person |
| other | | reconnects, waiting longer each time |

## Approving on the device

Only for the `computer` actions. See [APPROVALS.md](APPROVALS.md). A device that can ask with Touch ID sends
`"approves":true` in `hello` and `status`. For an acting request pebble then
does the following:

1. It sends `check` with the action and its params, plus `level` (`routine` or
   `sensitive`) and `reason` from its own rules and judge. Nothing runs.
2. The app answers with its own `level`, never below pebble's, and `label`, what
   it sees there, plus `on_its_own` and `auto` (bool). `check` does not use up the `capture_id`.
   Once pebble has called an action sensitive, the next one with that
   `capture_id` is, too.
3. Routine: the table says whether pebble sends the action or asks in the chat
   first. Sensitive: pebble sends the action at once, and the app asks with
   Touch ID before it acts, in every mode.

| Chat | `on_its_own` false | `on_its_own` true |
|---|---|---|
| Ask | asks | runs |
| Auto | runs if `auto`, otherwise asks | runs |
| Full access | runs | runs |

"Runs" for an app on its own needs a confident judge, as before. `auto` is true
for a small part of what is routine, listed in [APPROVALS.md](APPROVALS.md), and
never for something sensitive. For `open` it is true if the app is Allowed or On
its own in Settings, by the same signer. Missing counts as false.

`auto` holds for the window as it was at `check`. So pebble puts `"auto":true`
into the params of an action that runs only for that reason, also of `open`. If
the action is not `auto` any more when it arrives, the answer is `stale`:
nothing was done and nobody was asked. The `capture_id` is still good then, so
pebble sends `check` once more, and shows a card if that says `auto` false. If
that `check` is `stale` too, the window changed, perhaps in the middle of the
action: look again, and do not repeat it blindly. Without `auto`, or
with false, nothing changes. Anything but a bool is `failed`.

The action carries `level` and `reason?` in its params as well, also for `open`.
The app takes the strictest of that, of `check` and of its own; an unknown
`level` is `failed`. After a "no", or no answer, sensitive actions in
this app are `denied` without asking for 2 minutes, whichever chat they come from.

The app does not rely on step 1: it works out the level again when the action
arrives, and asks if it is sensitive. An action that was only allowed as routine
and turns out sensitive is asked, not refused.

## Actions: computer (macOS)

| Action | Params | Data |
|---|---|---|
| `list_apps` | | `apps`: `[{bundle_id, name}]`: the installed apps that can be used at all. Blocked ones are left out; what the person chose for the others is not told |
| `observe` | `app` (bundle id), `screenshot` (bool) | `capture_id`, `app`, `window` (title), `width`, `height`, `elements`: `[{ref, role, name, value?, x, y, w, h}]`, `more`, `screenshot?` (base64 JPEG), `note?` |
| `check` | `action`, `params` (as for that action), `level` (`routine` or `sensitive`), `reason?` | `level`, `label`, `on_its_own`, `auto`; nothing runs, see above |
| `open` | `app` (bundle id), `screenshot` (bool) | a new observation |
| `click` | `capture_id`, `ref` **or** `x`,`y`; `button`, `count` | a new observation |
| `type` | `capture_id`, `ref?`, `text` | a new observation |
| `key` | `capture_id`, `keys` (`cmd+n`, `return`) | a new observation |
| `scroll` | `capture_id`, `ref?`, `direction`, `amount` | a new observation |
| `end` | | `{}`; the chat is finished with the Mac |

`open` starts an app in the background, never with a document or an address. It
counts as acting, but takes no `capture_id`. If the app runs already, it is asked
for a window if it has none. The app waits up to 10 seconds for the window, then
answers `failed`; a later `observe` may still work.
All acting requests take `level` and `reason` (see above).
When `open`, `click`, `type`, `key` or `scroll` was done and only the look
afterwards fails, or it ended halfway, the control answers `failed`, whatever the
reason; the message says so.
Control characters in `text`, except line breaks and tab, and U+F700 to U+F8FF
are `failed`: apps take them as keys.
`click`, `type`, `key` and `scroll` take `screenshot` (bool) as well; without it
the choice of the last look counts. `more` is true when the window has more
elements than were sent. `note` says what may have kept an action from working.
`amount` counts notches of a mouse wheel, 3 lines each: 1 to 50, 3 if left out.
Coordinates are pixels of the screenshot, from the top left of the window.
A `capture_id` is valid for one action. If the window, or the element meant,
changed since then, the app answers `stale` and does nothing. Values of
password fields are never sent.

## Actions: calendar and reminders (iOS and macOS)

Times are ISO 8601 with offset; all-day events use dates. `calendar_id` and
`list_id` come from the lists. Only calendars and lists the person switched on
in the app are visible.

| Action | Params | Data |
|---|---|---|
| `calendar_list` | | `calendars`: `[{id, name, writable}]` |
| `calendar_events` | `start`, `end` (at most 62 days), `calendar_id?`, `query?` | `events`: `[{id, calendar_id, title, start, end, all_day, location?, notes?, repeats, others?}]`, `more` |
| `calendar_create` | `calendar_id`, `title`, `start`, `end`, `all_day`, `location?`, `notes?`, `alert_minutes?` | `event` |
| `calendar_update` | `id`, `expect` (`title`, `start`, `notes?`, `location?`), changed fields of `calendar_create` except `calendar_id` | `event` |
| `calendar_delete` | `id`, `expect` (`title`, `start`, `notes?`, `location?`) | `{}` |
| `reminder_lists` | | `lists`: `[{id, name, writable}]` |
| `reminder_items` | `list_id?`, `done` (bool) | `items`: `[{id, list_id, title, due?, done, notes?}]`, `more` |
| `reminder_create` | `list_id`, `title`, `due?`, `notes?` | `item` |
| `reminder_complete` | `id`, `expect` (`title`, `due?`), `done` | `item` |

`expect` is what the person saw when approving; a mismatch is `stale`. Updating
or deleting a repeating event touches that one occurrence only.

Details both sides rely on:

- `end` of an all-day event is its last day: a one-day event has `start` = `end`.
- In an update a missing field stays as it is, an empty string clears it, and a
  new `start` without `end` keeps the length.
- `expect.notes` and `expect.location` are the full text; an empty string means
  there was none. Missing means not compared, so pebble sends them whenever the
  person saw them or the change replaces them.
- `expect.due` is `due` as it was sent; an empty string means there was none.
  Missing means not compared. Pebble should always send it: a repeating reminder
  keeps its id and title from one day to the next.
- `all_day` alone changes nothing: it has to fit `start` and `end`, else `failed`.
- A text that makes an answer too large is shortened and ends in "… (shortened)";
  no entry is left out for it. As `expect` such a text is `stale`, and the
  message says so: looking again in the same way would shorten it again.
- `alert_minutes` in an update: missing keeps the alerts, a number replaces them
  all with one, `null` removes them.
- `others` is true for an event with other people in it. Changing or deleting it
  is answered `denied`, so pebble can say no without asking.
- Params a calendar or reminder action does not have, also inside `expect`, are
  answered `failed`, never ignored: a dropped one would be reported as done.
- The app sends `permissions` with `calendar`, `reminders` and `changes` (bool).
  With `changes` false, a change is answered `denied`.
- `timeout` means that the change may have been saved, also when macOS does not
  say. Any other error means that nothing was changed. When Stop or a switch
  ends a change that is running, the answer waits until it is known: the entry if
  it was saved, `timeout` if that is unclear, else `stopped` or `off`.
- Ids belong to the device that sent them. On another one they are `stale`.
- The Mac answers `locked` while its screen is locked.

## Actions: location (iOS)

| Action | Params | Data |
|---|---|---|
| `location_get` | | `lat`, `lon`, `accuracy_m`, `approximate`, `place?` (town or district), `time` |
| `places_search` | `query`, `radius_m?`, `near?` (`{lat, lon}`; default: here) | `places`: `[{name, category?, address?, lat, lon, distance_m, phone?, url?}]` |

The app knows its position only while it is in use; otherwise `off`. With
approximate location `approximate` is true and distances are rough.

## Actions: home (iOS)

| Action | Params | Data |
|---|---|---|
| `home_list` | `home_id?` | `homes`, `rooms`, `accessories`: `[{id, room_id, name, kind, reachable, state, controllable}]`, `scenes`: `[{id, name, controllable}]` |
| `home_set` | `id`, `expect` (`name`), `state` (`on`, `brightness`, `target_temperature`, …) | `accessory` |
| `home_scene` | `id`, `expect` (`name`) | `{}` |

Locks, doors, garage doors, alarms and cameras always have `controllable`
false, and so has every scene that contains one. The app refuses them with
`blocked`, whatever was approved.

## Error codes

`off` computer use is switched off · `stopped` the person pressed Stop ·
`locked` the screen is locked · `permission` a macOS permission is missing ·
`blocked` the app can never be used · `denied` the person refused the app ·
`stale` look again · `timeout` · `unsupported` · `failed`

Once a `computer` request has sent anything to an app, it ends with `failed`,
`stopped` or `timeout`, or with the connection (`disconnected` in pebble), never
with another code. It may then have been done, in part or fully.
