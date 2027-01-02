import Foundation
import Testing
@testable import NagCore

struct PastedNagsTests {
    let calendar = Fixture.calendar
    let now = Fixture.date(28, 10)

    private func read(_ text: String) -> PastedNags {
        PastedNags(text: text, now: now, calendar: calendar)
    }

    @Test func readsAJSONCodeBlockFromAnAssistantReply() {
        let pasted = read("""
            Sure! Here are your nags:

            ```json
            {"nags": [
              {"title": "Call the dentist", "start": "2026-10-29T09:00", "source": "ChatGPT", "external_id": "dentist"},
              {"title": "Pills", "times": ["09:00", "21:00"], "days": ["mon", "fri"], "interval_minutes": 5}
            ]}
            ```

            Let me know if you want changes.
            """)
        #expect(pasted.problems.isEmpty)
        #expect(pasted.requests.count == 2)
        #expect(pasted.requests[0].title == "Call the dentist")
        #expect(pasted.requests[0].startAt == Fixture.date(29, 9))
        #expect(pasted.requests[0].source == "ChatGPT")
        #expect(pasted.requests[0].externalID == "dentist")
        #expect(pasted.requests[1].times?.map(\.minute) == [9 * 60, 21 * 60])
        #expect(pasted.requests[1].times?.map(\.weekdays) == [[2, 6], [2, 6]])
        #expect(pasted.requests[1].intervalMinutes == 5)
    }

    @Test func readsABareObjectOrList() {
        #expect(read(#"{"title": "Bins", "repeat": "weekly"}"#).requests.map(\.repeatRule) == [.weekly])
        #expect(read(#"[{"title": "A"}, {"title": "B", "start_in": "30m"}]"#).requests.map(\.title) == ["A", "B"])
        #expect(read(#"[{"title": "B", "start_in": "30m"}]"#).requests.first?.startAt == now.addingTimeInterval(1800))
    }

    @Test func readsBooleansAndUnlimitedSnoozes() {
        let request = read(#"{"title": "x", "break_through_focus": false, "unlimited_snoozes": true}"#).requests.first
        #expect(request?.breakThroughFocus == false)
        #expect(request?.snoozeLimit == .unlimited)
    }

    @Test func readsNagLinksInMarkdown() {
        let pasted = read("Tap [this](nag://add?title=Water+plants&in=2h) or nag://add?title=Stretch.")
        #expect(pasted.requests.map(\.title) == ["Water plants", "Stretch."])
        #expect(pasted.requests.first?.startAt == now.addingTimeInterval(7200))
    }

    @Test func theSameNagTwiceIsReadOnce() {
        let pasted = read(#"nag://add?title=Call%20mum {"title": "Call mum"}"#)
        #expect(pasted.requests.map(\.title) == ["Call mum"])
    }

    @Test func recognizedFieldsWithoutATextFormAreReportedNotDropped() {
        for json in [
            #"{"title": "A", "start": {"x": 1}}"#,
            #"{"title": "A", "days": {"x": 1}}"#,
            #"{"title": "A", "days": [{}]}"#,
        ] {
            let pasted = read(json)
            #expect(pasted.requests.isEmpty, "\(json)")
            #expect(pasted.problems.count == 1, "\(json)")
        }
    }

    @Test func aLinkInsideJSONIsNotANagOfItsOwn() {
        let pasted = read(#"{"title": "A", "notes": "See nag://add?title=Example"}"#)
        #expect(pasted.requests.map(\.title) == ["A"])
    }

    @Test func linksAndJSONAreReadInDocumentOrder() {
        let pasted = read(#"{"title": "A", "external_id": "a"} nag://add?title=B {"title": "A2", "external_id": "a"}"#)
        #expect(pasted.requests.map(\.title) == ["A", "B", "A2"])
    }

    @Test func identicalCustomSchedulesAreReadOnce() {
        let pasted = read(#"[{"title": "Pills", "times": ["09:00"]}, {"title": "Pills", "times": ["09:00"]}]"#)
        #expect(pasted.requests.count == 1)
    }

    @Test func aListedNagWithoutATitleIsReported() {
        let pasted = read(#"{"nags": [{"notes": "x"}, {"title": "Ok"}]}"#)
        #expect(pasted.requests.map(\.title) == ["Ok"])
        #expect(pasted.problems == ["A nag needs a title."])
        #expect(read(#"{"notes": "unrelated"}"#).isEmpty)
    }

    @Test func emptyListsAreInvalidNotOmitted() {
        for json in [#"{"title": "A", "days": []}"#, #"{"title": "A", "times": []}"#] {
            let pasted = read(json)
            #expect(pasted.requests.isEmpty, "\(json)")
            #expect(pasted.problems.count == 1, "\(json)")
        }
    }

    @Test func hugeDelaysAreInvalidNotATrap() {
        let pasted = read(#"{"title": "A", "start_in": "1000000000000000000d"}"#)
        #expect(pasted.requests.isEmpty)
        #expect(pasted.problems.count == 1)
    }

    @Test func longMalformedTextIsBoundedAndReported() {
        let pasted = read(String(repeating: "[", count: 400_000))
        #expect(pasted.requests.isEmpty)
        #expect(pasted.problems == ["Only the first 256 KB was read."])
    }

    @Test func nullAndUnknownFieldsAreIgnored() {
        let pasted = read(#"{"title": "A", "start": null, "foo": {}}"#)
        #expect(pasted.requests.map(\.title) == ["A"])
        #expect(pasted.requests[0].startAt == nil)
        #expect(pasted.problems.isEmpty)
    }

    @Test func badItemsAreReportedAndTheRestKept() {
        let pasted = read(#"[{"title": "Good"}, {"title": "Bad", "repeat": "yearly"}, {"title": " "}]"#)
        #expect(pasted.requests.map(\.title) == ["Good"])
        #expect(pasted.problems == ["“yearly” isn't a valid repeat.", "A nag needs a title."])
    }

    @Test func ignoresTextWithoutNags() {
        #expect(read("Just some text {not json} and [a list].").isEmpty)
        #expect(read(#"{"name": "no title here"}"#).isEmpty)
    }

    @Test func bracesInsideStringsDontEndTheObject() {
        #expect(read(#"{"title": "Fix } and ]", "notes": "a {b}"}"#).requests.first?.notes == "a {b}")
    }

    @Test func capsHowManyOnePasteAdds() {
        let items = (1...30).map { #"{"title": "n\#($0)"}"# }.joined(separator: ",")
        let pasted = read("[\(items)]")
        #expect(pasted.requests.count == PastedNags.limit)
        #expect(pasted.problems.count == 1)
    }

    @Test func instructionsExampleIsReadable() {
        let instructions = PastedNags.assistantInstructions(timeZone: TimeZone(identifier: "Europe/London")!)
        #expect(instructions.contains("Europe/London"))
        #expect(read(instructions).requests.map(\.title) == ["Call the dentist"])
    }
}
