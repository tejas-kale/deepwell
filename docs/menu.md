# Weekly menu on demand (ticket 09)

Code: `Packages/DeepwellCore/Sources/DeepwellMenu`. App glue: `Apps/Deepwell/MenuController.swift`, `MenuView.swift`
(the Current Focus column in `LibraryView` shows the picked bundle, or the menu with Build Menu / Rebuild).
`DeepwellTagging/AnthropicClient.swift` is a small shared Messages API client reusing `APIKeyStore`/`HTTPTransport`.

- **Eligible:** status `unread` or `reading` and a known length. Length = `duration_minutes`, else `ceil(word_count / reading speed)`
  (`ReadingTime`; 230 words/min unless changed in Settings); partly-read items count the remaining share. Items with neither are excluded.
- **Prompt:** id | title | type | tags | minutes | summary for up to 250 items, plus "recently picked topics" (`MenuService.recentTopics`,
  last 4 picks). Model `claude-sonnet-5-5`.
- **Sizing: time only.** Up to 4 h per bundle (aim close to it), at least 2.5 h and 3 items, no item cap; 1-5 bundles.
  (The old 5-7 items at 4-6 h could not be met by a library of mostly 5-25 min articles; the model then, most likely, answered in prose.)
- **Validation policy (`MenuValidator`):** repair unknown/duplicate ids (drop them), cut a bundle over 4 h from the
  end (deepest items go; they stay free for later bundles); drop bundles under 3 items or 2.5 h; keep max 5. No
  survivors, or a reply that is not JSON (the error quotes its start): retry once
  with the problems fed back to the model, then throw. Less than one bundle of material (3 items, 2.5 h): no API
  call. Output budget 8000 tokens so a long reply is not cut mid-JSON. Minutes come from our
  data, never the model.
- **Persistence:** The Mac stores the generated menu in `<library>/.deepwell/menu.json`; existing picks and history
  in that file still load. The first run imports the old Application Support file (ticket 13, docs/storage.md).
- **Queue:** Progress is derived from the index (`QueueProgress`, time-weighted). Each row shows the item's full reading
  time at the current reading speed, the same as the reader header (both use `ReadingTime`). The minutes saved with the
  pick are used only when the item is missing or has no known length. Rebuilding the menu keeps the
  active queue. Picking a generated bundle can replace a manual list and vice versa.

## Manual Current Focus (issue 47, simplified in issues 49 and 51)

On Mac, **Library → Build New Focus** is a submenu with **Automatic** (rebuilds and opens the Weekly Menu) and **Manual** (opens the **New Focus** sheet); Current Focus no longer shows a New Focus button. The Mac sheet aligns **New Focus**, the **Focus title** field and **+ Add Captures** on one left edge, lists selected captures above **Add Captures** in reading order with reorder and remove controls, picks multiple captures in selection order from a searchable checkbox pop-up (**Finish** confirms, **Cancel** discards only pending picks), and shows one subtle live time indicator (for example `0 / 300–360 min`) beside **Cancel** and **Create Focus** in the footer.

On iPhone and iPad, choose **+ New Focus** at the trailing edge of the Current Focus navigation toolbar. One sheet asks for a title, lists the captures in reading order, and searches eligible captures by title or tag in that same sheet. The remaining time and the inclusive **Shortest bundle** and **Longest bundle** stay beside those controls, including how many minutes are still needed or how far over the limit the draft is. **Create Focus** stays off until the title, the captures and those limits are valid. On iPhone the sheet's leading and trailing actions are the `xmark` and `checkmark` symbols, labelled Cancel and Create Focus; iPad uses those words in the toolbar.

On mobile, when a focus is already active, the sheet says that creating one replaces it as Current Focus. Cancel discards the draft, successful creation returns to Current Focus, and a save error leaves the draft open. **Edit Focus** stays with the active manual list. The editor uses the reading speed from Mac Settings. The three values sync through iCloud's key-value store. Completed captures remain visible at zero remaining minutes when you edit a manual list.

Saving a new list starts a new reminder pace. Editing keeps the original start and updates the existing topic in
recent history. Both origins use the same queue, reader, downloads and reminders.

The shared app code is in `Apps/Nudge/CurrentFocus/`. Each save is an immutable revision in the shared iCloud
library. An offline save takes effect from the device cache immediately and uploads on reconnect. Concurrent
revisions remain available under **Resolve Focus Changes** until a chosen version reaches every device.

The shared service tests simulate independent devices, offline relaunch, competing saves and resolution.
`ManualFocusCreationTests` covers the budget, title and tag search, the replacement explanation, the creation
actions each platform's sheet reads (an invalid draft disables the iPhone tick), cancel and a failed save, and
that Edit Focus stays with the manual list while Resolve stays available in a conflict. VoiceOver on an iPhone
and the sheet layout on a device are still unchecked.
Fixture-based iPhone and iPad UI runs create a list, rename it and open a queued article. Live iCloud delivery
across physical devices is still unverified.

## Original Weekly Menu verification (ticket 09)
Verified: `swift test` (stubbed model: sizing, eligibility, validation repair/drop, retry, persistence across a new
service instance, progress); `xcodegen` + unsigned `xcodebuild build`.
Not verified: any real Anthropic call or whether Sonnet follows the sizing instructions often enough (the retry
may fail on real output; unmeasured), the SwiftUI views (compiled, never run), queue progress refresh while the sheet
is open (refreshes on open/pick only), opening items from the queue.

# On demand only (ticket 10 removed)

The Monday 07:00 schedule and its notification were removed: the menu is built only when you press Build Menu /
Rebuild in the Current Focus column (or Library > Weekly Menu, ⇧⌘M, to show it). `MenuSchedule.swift`,
`ScheduleTests.swift` and `MenuNotifications.swift` are gone. Eligibility is unchanged: unread and in-progress items
with a known length; finished items, including the previous focus list's, are never offered. The previous pick's topic
is still sent as a "recently picked topic" to deprioritise.

# Settings > Weekly Menu

Everything above that was a constant is now `MenuSettings` (DeepwellMenu/MenuTypes.swift), stored as JSON in
UserDefaults (`menu.settings`) by `Apps/Deepwell/Preferences.swift`: model (default `claude-sonnet-5-5`), effort
(default medium), the system prompt template, max/min bundle minutes, min items, max bundles, words per minute,
candidate cap, and how many recent picks to deprioritise. The template's `{max_minutes}`, `{min_minutes}`,
`{min_items}` and `{max_bundles}` are filled in from the sizing, so prompt and validator agree. Changes apply to the
next Build Menu / Rebuild (`MenuController` makes a fresh `MenuService` per use). Stored JSON missing a field
decodes that field to its default.

The **Nudges** section lives in **Settings > General** (ticket 11): an on/off switch (default on) and a
nudge time (default 19:00; the picker is greyed out while nudges are off). Both are `NudgeSettings`, stored as JSON in
UserDefaults (`nudge.settings`) and mirrored by `Preferences` (`NudgeSettings.write(to:)`) to the iCloud key-value
store keys `nudge.enabled` and `nudge.time` on every change and at launch, so this Mac's values win; the iPhone only
reads them. A change restarts the Mac's nudge timer straight away, and switching nudges on asks for notification
permission if it was never asked. Each device applies them at its next nudge check. Restore All Defaults (in Weekly
Menu > Advanced…) resets these too.

# Nudges (ticket 09, spec 08)

When the current focus falls behind the week's pace, Deepwell sends one evening notification, from the iPhone when it
has claimed the evening and otherwise from the Mac: "Behind on <topic> this week", "Pick up '<title>' (<n> min left)".
Clicking or tapping it opens that item in the reader.

Code: `DeepwellMenu/ReadingNudge.swift` makes every decision. Shared by both apps:
`Apps/Nudge/UserNotificationNudgeScheduler.swift` (the iCloud key-value store, the `UNUserNotificationCenter` adapter,
the permission request and the click or tap). Mac glue: `Apps/Deepwell/NudgeController.swift` (triggers) and
`LibraryView` (routing the click). iPhone glue (ticket 10): `Apps/DeepwellMobile/PhoneNudgeController.swift`, run from
`MobileAppModel` (triggers), and `MobileRootView` (routing the tap).

- **Behind:** expected share = (now − `pickedAt`) ÷ (end of `pickedAt`'s ISO week − `pickedAt`). Behind when expected
  share − `QueueProgress.fraction` > 0.15 (`MenuSettings.nudgeBehindMargin`, a constant, not a setting). The pace
  clock starts at the pick, so a Thursday pick is not instantly behind.
- **No nudge** without a queue, on the pick's calendar day, from the end of the pick's ISO week, when the fraction is
  1, when nudges are off, or when today is already recorded as nudged.
- **Article:** among queue rows whose item is in the library, the first `reading` one, else the first `unread` one.
  Minutes left = the row's full minutes × (1 − progress), rounded up, at least 1 (snapped to a millionth of a minute first, so
  floating-point noise such as 10 × (1 − 0.7) = 3.0000000000000004 gives 3, not 4). The payload is the item id.
- **iPhone (ticket 10):** on launch (when Current Focus loads), every foreground and every index refresh (files
  synced, or the reader changed an item) before tonight's nudge time: if eligible and behind, it schedules the
  notification for the nudge time (iOS delivers it without waking the app) and writes today's claim,
  `nudge.phoneClaimedOn`. Otherwise it cancels any pending nudge and clears the claim. A schedule the system did not
  take (no permission) claims nothing, so the Mac still covers the evening. From the nudge time on the phone does
  nothing: no late delivery, and a scheduled nudge stays. A scheduled nudge can be stale if I caught up on the Mac
  after the phone app last ran (accepted in the spec).
- **Mac timing:** at the nudge time while the app runs, and on wake or launch from the nudge time until 22:00. If
  eligible and behind and there is no iPhone claim for today, it delivers now and, only if the notification was
  handed to the system, writes "nudged today" (a denied or unanswered permission records nothing, so a later check
  that evening can still nudge). Index refreshes do not trigger it. The timer restarts when the settings change and
  wakes at least every 5 minutes; a wake-up up to 6 minutes after the nudge time still counts as on time, and a nudge
  time missed by more (the Mac was asleep) is left to the wake check. One check runs at a time.
- **Edge cases (accepted in spec #8):** moving the nudge time earlier, to before the moment the phone next runs, leaves
  the nudge already scheduled for the old time in place, because from the new nudge time on the phone does nothing; it
  fires at the old time, and the claim keeps the Mac quiet. The key-value store syncs eventually, so a claim or a
  "nudged today" that has not reached the other device yet can occasionally mean a nudge from both devices.
- **Shared state:** `NSUbiquitousKeyValueStore` (entitlement `com.apple.developer.ubiquity-kvstore-identifier`,
  `$(TeamIdentifierPrefix)com.tejaskale.deepwell`). Keys: `nudge.enabled` (Bool, default on), `nudge.time` (minutes
  after midnight, default 1140 = 19:00), `nudge.nudgedOn` and `nudge.phoneClaimedOn` (both "yyyy-MM-dd", local day).
  Both app targets carry the entitlement with the same identifier. Nothing is written to `menu.json`. The Mac writes
  the two settings from Settings > General (above); a store without them means the defaults.
- **Permission:** asked once per app run (only while undetermined) when nudges are on, at the first library open on
  the Mac (or when nudges are switched on in Settings) and before the iPhone's first decision; that first check waits
  for the answer. If it is denied, the adapter delivers
  and schedules nothing and the rest of Deepwell is unaffected.
- **Click:** opens the item in the reader with Current Focus in the middle column. If the item is not on this Mac or
  is `done`, it shows Current Focus only. A click that launches the app is kept until the library view is ready.
- **Tap on the iPhone:** the Current Focus tab with the item's reader pushed (iPad: Current Focus with the item in the
  reader column). If the item is not on the device yet (not synced) or is `done`, Current Focus only. A tap that
  launches the app is kept until the library is open.

## Verified vs not (2026-11-21)
Verified: `ReadingNudgeTests` (34 tests through `ReadingNudge` with a fake clock, a fake key-value store, a recording
scheduler and stub items: pace either side of the margin, a mid-week pick, every no-nudge rule, article choice, missing
items, rounding (including floating-point noise), nothing recorded when delivery fails, Mac launch/wake/scheduled
timing and the 22:00 cut-off, "nudged today", settings and defaults, and settings written by
`NudgeSettings.write(to:)`: switched off means no nudge, a custom time is honoured. Ticket 10: the phone schedules for
19:00 or the stored time and claims when behind, cancels and clears once caught up or with nudges off, does nothing
from the nudge time, and claims nothing when it could not schedule; the Mac defers on today's claim and delivers on another day's claim; one nudge with both
devices).
`NudgeController.swift` typechecks against `DeepwellMenu` in Swift 5 and Swift 6 language modes, with
`UserNotificationNudgeScheduler.swift` (ticket 10). After ticket 10 the whole `Deepwell` (macOS) and `DeepwellMobile`
(iOS simulator) source sets, each with `Apps/Shared` and `Apps/Nudge`, typecheck in Swift 5 mode against the package
modules (macro plugins loaded directly with `-load-plugin-library`). Neither app was built with xcodegen and
xcodebuild, and nothing was linked or run.
Not verified: a real notification, the permission prompts, the click and tap routing (warm and cold launch, iPhone and
iPad), the wake observer, the timer firing at the nudge time, the iOS scheduled notification firing while the app is
not running, the iCloud key-value entitlement being provisioned on both targets, and real sync of the settings and the
claim. Check by hand: one nudge with both devices running; tap routing on the iPhone. Ticket 11's Settings section,
`Preferences` and the timer restart on a settings change have not been run (they typecheck with the whole Mac app, as
above): open Settings > Weekly Menu, change the time and the switch, and check the next nudge follows.
