# Testing

```bash
swift build --build-tests && swift test
swift format lint --strict --parallel --recursive Package.swift Sources Tests scripts
scripts/check_secrets.py
```

`swift format format --in-place --parallel --recursive …` fixes most of what the
second one finds. CI runs all three, with warnings as errors, and
`scripts/bundle.sh`. It uses the Xcode version named in `ci.yml`.

Tests need no network, no real pebble and no macOS permission. They run against
fakes: `FakeMac` is a Mac that writes down the events it would send,
`FakeControl` stands in for `PebbleControl`, `FakePebble` and `PageServer` are
small servers on localhost.

`Tests/PebbleKitTests/Recordings` holds whole chats as a throwaway pebble with a
made-up model sent them. `RecordedChatTests` plays them and compares the result
with pebble's own history. Never record from a pebble that somebody uses.

## Which test holds which safety rule

| Rule in [SAFETY.md](SAFETY.md) | Tests |
|---|---|
| 1 off until switched on | `offByDefault`, `offUntilSwitchedOn`, `switchingOffAnswersEverything` |
| 2 the Mac asks with Touch ID, blocked is never asked | `ApprovalTests`, `AppListTests`, `SavedAppsTests`, `TouchIDTests`, `theCertificateHasToConfirmTheTeam`, `theSigner`, `theFourSettings`, `anotherAppUnderTheSameIdIsAskedAbout`, `theProcessCountsNotOnlyTheFile`, `theListDoesNotShowTheSettings`, `asking`, `browsers`, `noQuestionForWhatCanNeverBe`, `alwaysIsRememberedAndBlockedIsNeverAsked`, `damagedListsSwitchComputerUseOff`, `titlesArePlain`, `allowCountsOnlyAfterAMoment` |
| 2 sensitive actions take a touch | `LevelTests`, `howMuchTypingWouldReplace`, `theButtonsOfADialog`, `whatMayRunInAuto`, `openingInAuto`, `autoThatIsOver`, `openingInAutoThatIsOver`, `aSheetBehindALongList`, `textThatIsReallyAKey`, `afterANoNobodyIsAskedForAWhile`, `theLevelSentWithTheActionCounts`, `sensitiveActionsTakeATouchEveryTime`, `afterTheTouchEverythingIsCheckedAgain`, `aTouchDoesNotLast`, `checkingDoesNothing`, `theStricterSideWins`, `withoutATouchNothingSensitiveHappens` |
| 3 only the allowed app's window | `aCaptureWorksOnce`, `aChangeIsStaleAndNothingIsSent`, `findingTheWindow`, `onlyThePictureOfThisWindow`, `partsOfOtherProcessesAndFilePanels`, `shortcutsUseTheMenuButOnlyTheAppsOwn`, `contextMenusDoNotReachOtherApps`, `whatChangesDuringTheSearchStopsTheClick`, `onlyTheAppsOwnWindowIsPhotographed`, `hiddenWindowsAreListedToo`, `openingFollowsTheRulesOfTheApp`, `aStopBeforeOrAfterOpening`, `onlyTheAppThatWasMeantIsOpened`, `aMenuEntryThatChangesBeforeItIsUsed` |
| 4 Stop | `stopHoldsForEveryChatUntilSwitchedOnAgain`, `stopWorksWithNothingListed`, `stopInTheMiddleOfALongText`, `stopWhileAskingBeatsTheAnswer`, `whatWasSeenBeforeAStopDoesNotCountAfterIt`, `theGateIsAskedBeforeEveryKindOfEvent`, `preferencesSurviveARestart` |
| 5 visible while active | `LivePanelTests`, `theMenuBarShowsAnActiveChatWithStop`, `anEmptyIDIsNoRequest`, `aLostConnectionEndsTheChats` |
| 6 locked screen | `aLockedScreen`, `nothingWhileTheScreenIsLocked`, `theLockIsCheckedAgainBeforeEveryChange`, `aCreateIsCheckedBeforeItIsSaved`, `whenTheScreenCountsAsLocked` |
| 7 passwords | `passwordsAreNeverRead`, `fieldsThatDoNotSayWhatTheyAreHideTheirValue`, `aButtonWithoutASubroleHidesItsValue`, `whatCannotBeReadIsNotMissing` |
| 8 never pebble itself | `alwaysIsRememberedAndBlockedIsNeverAsked`, `pebblesPageIsBlocked`, `aPageThatAppearsBeforeTheClick`, `aWindowThatCannotBeSearchedIsNotUsed`, `pebbleBelowAnyElement`, `aPageThatAppearsWhileReading`, `developerToolsStayClosed`, `anotherAddressStartsClean`, `pebbleUnderAnotherNameIsNeverAsked`, `OwnAppTests` |
| 9 https only | `accepts`, `refuses`, `tellsWhatIsWrong`, `neverFollowsARedirectWithTheCookie`, `cookieOfThisHostOnly` |
| the login of `PebbleKit` | `sendsTheLoginToPebbleOnly`, `doesNotFollowARedirect`, `aCookieIsNeverSentBack`, `anIdStaysOneStepOfThePath`, `aLoginBelongsToOneAddress`, `whatTheKeychainIsAskedFor`, `theTokenIsNeverPrinted`, `aLateRenewalDoesNotLogInAgain`, `saysWhenTheKeychainKeepsTheLogin`, `aLoginOfSomebodyElseDoesNotStayBehind`, `LateAnswerTests`, `nothingComesAfterSigningOut`, `aStreamNeverGoesOnAsSomebodyElse` |
| 8 approving in the app itself | `ApprovalRuleTests`, `ApprovalTests` of `PebbleKit`, `PersonPressTests`, `ChatWindowTests`, `whatCannotBeSeenHasToBeReadAgain`, `theEndCountsOnlyWhereItCanBeSeen`, `theNativeChatsAreOffAtFirst` |
| a new chat asks as the start page said | `StartTests`, `aChangeThatDidNotHappenIsAnError`, `theOlderAnswerIsBetterThanNone` |
| nobody writes as somebody else in the native chats | `neverSentInTheNameOfSomebodyElse`, `anAnswerIsNeverThatOfSomebodyElse`, `whatSomebodyElseWroteIsNotSent`, `whatFailsIsNotSaidToTheNextPerson`, `nothingOfOnePersonIsShownToTheNext`, `theLoginIsHandedOnOnce` |
| 4 Stop and the calendar | `worksWithComputerUseOffAndStopped`, `stopEndsReadingAtOnce`, `stopRefusesWhatIsWaitingFirst`, `switchingComputerUseOffLeavesItAlone` |
| 10 calendar and reminders off at first | `offAtFirstAndMacOSIsNotAsked`, `macOSAsksWhenOneIsSwitchedOn`, `everythingIsOffAtFirst`, `oneSwitchDoesNotOpenTheOther`, `onlyPickedCalendarsAreVisible`, `nothingPickedIsNotAll`, `anUnknownCalendarIsNotAll`, `theAppConnectsTheRules`, `offersOnlyWhatIsOnAndAllowed`, `anotherAddressStartsClean` |
| 11 only what was approved | `changesOnlyWhatWasApproved`, `notesAndLocationAreCompared`, `readingOnlyRefusesEveryChange`, `unknownParamsAreRefused`, `allDayAloneIsNotIgnored`, `reminders`, `theDayOfAReminderIsCompared`, `aFailedChangeLeavesNothingBehind` |
| 12 other people, repeating events | `refusesWhatIsNotOurs`, `otherPeopleAreSeen`, `anInvitationFromAMomentAgoCounts`, `onlyTheOneOccurrence`, `theOccurrenceIsFoundByItsStart` |
| 13 what may be saved | `stopWaitsForWhatMayBeSaved`, `theChatIsCalledStoppedAfterTheAnswer`, `lessAccessWaitsForWhatMayBeSaved`, `whatMayBeSavedIsNeverNotDone`, `whatMayBeSavedStaysUnclear`, `aSavedChangeIsAnsweredHoweverLong`, `neverTwoChangesAtOnce`, `aLateLookDoesNotLetASecondChangeStart`, `nothingIsSavedAfterACancel` |

## By hand

What needs a screen, a permission or a click cannot run in CI. Try it with the
fake pebble, never with someone's real one:

```bash
python3 scripts/fake_pebble.py
PEBBLE_CONFIGURATION=debug scripts/bundle.sh
PEBBLE_DEMO_CONTROL=1 dist/pebble.app/Contents/MacOS/pebble
```

With `PEBBLE_DEMO_CONTROL=1` (debug builds only) requests are answered without
touching any app.

1. First run asks for the address. `http://localhost:8099` works, another
   `http://` address is refused.
2. Log in on the page. Settings shows "Connected".
3. Links to the other site open in the default browser. Upload, download, blob
   download, confirm and prompt work.
4. Microphone and camera: macOS asks the first time, then the page's name shows.
5. Switch computer use on, press `list_apps`: the menu bar icon changes and a red
   Stop appears. Click it: the page shows `stopped`, and every chat gets `stopped`
   until computer use is switched on again.
6. The same with ⌃⌥⌘ and the period key while another app is in front.
7. Press `observe`: the question appears. Its Allow buttons wait a second, Return
   does not answer it, and it goes away after 30 seconds. "Once…" and "Always…"
   lead to Touch ID; cancelling that is a no. The same for `click`, which shows a
   made-up sensitive action. Try it once with the lid closed.
   With a real app: the small panel shows its picture, stays beside its window,
   and its Stop works while the other app keeps the keyboard. With the app over
   the whole screen, clicks go through the panel.
8. Settings, "Add Apps…": add two apps with one touch, change one to "Never"
   without a touch and back with one. Terminal is greyed out.
9. Stop the fake pebble: Reload shows the page with Retry. Start it: the app
   connects again by itself.
10. Without `PEBBLE_DEMO_CONTROL`, with both permissions granted, and only on
    Calculator: `observe` shows its window. `swift run pebble-try` does the same
    without the app.
11. `swift run pebble-try`, then `open`, with Calculator closed: it starts, and the
    app in front stays in front.
12. An Electron app that shows no private content: allow it and look, its
    elements are listed. A click by ref works in the background, `cmd+alt+i` is
    refused. Open its developer tools yourself and look: `blocked`.
13. Start a long text into a test app and lock the screen: the text stops, the
    answer is `locked`, and so is a look. After unlocking a new look works, and
    nothing was typed in between.
14. Calendar and reminders, with a calendar and a list made for the test: switch
    one on in Settings, macOS asks. Pick only the test calendar. `calendar_list`
    and `calendar_events` of the fake pebble show nothing else, also with computer
    use off. Without the permission Settings leads to System Settings, and after
    allowing it there the calendars appear without a restart.
    Then, in the test calendar only: change one event, delete one, and change one
    occurrence of a repeating event. Each is done once, and the other occurrences
    stay. Lock the screen before a change is approved: the answer is `locked`.
15. Settings: go through the four sections with the mouse, with the Tab and arrow
    keys and with VoiceOver, in light and dark. Make the window as small as it
    goes: nothing is cut off. A section that needs attention has an orange mark, and
    VoiceOver says so.
16. "Native chats" in Settings, with a throwaway pebble (the fake one has no
    chats). Log in, write, attach a file, stop, retry, and switch back to the page:
    it is logged in too. Log out: nothing of the chats is left. Log out on the web
    page instead, once with the switch on and once with it off: the native chats
    ask for the login. Log in as somebody else: the web page shows only theirs.
17. A card in a native chat. "Approve" works with a click, with Tab and the space
    bar, and with VoiceOver. It does nothing for a click sent by a script
    (`CGEventPost`), for a held space bar, and in the first moment after the card
    appears or moves. Return in the message box never answers a card. A long text
    has to be scrolled to its end first. Also try a click through Screen Sharing:
    it may be refused, and the card then says why. Close the window, let a card come
    and open it again: "Approve" waits a moment. With VoiceOver, "Show the end"
    leads to the end of a long text.
18. The start page of the native chats: pick a model, a project and "Auto", and send.
    The chat has all three, and the next one asks as usual again. "Use" works with
    a click, with Tab and the space bar, and with VoiceOver.
19. With an accent colour in System Settings that is not green, in light and dark:
    the ring around a field, selected text and the "OK" of a dialog are moss. The
    title bar has the colour of the page's bars, also when the page is set to the
    other look than the Mac. While the page loads, nothing flashes white or grey.
