import Testing

@testable import PebbleProtocol

@Test func onlyLookingDoesNotAct() {
    #expect(
        Action.allCases.filter { !$0.acts } == [
            .listApps, .observe, .end, .calendarList, .calendarEvents, .reminderLists, .reminderItems,
            .locationGet, .placesSearch, .homeList,
        ])
}
