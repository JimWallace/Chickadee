// Tests/APITests/Assignments/NewAssignmentFormContextTests.swift
//
// `NewAssignmentFormContext.redirectURL`: the one builder of the URL that
// sends an instructor back to the new-assignment form with what they typed.

import Testing

@testable import APIServer

@Suite struct NewAssignmentFormContextTests {

    private func context(type: String) -> NewAssignmentFormContext {
        NewAssignmentFormContext(
            title: "Lab 3: Vitals", dueAt: "2027-01-15T17:00", startsAt: "", sectionID: "sec-1",
            draftID: "d42", assignmentType: type)
    }

    /// The five form fields are always present, `draftID` first, and each
    /// value is percent-encoded.
    @Test func theFormFieldsAreAlwaysCarriedAndEncoded() {
        #expect(
            context(type: "").redirectURL()
                == "/instructor/new?draftID=d42&assignmentName=Lab%203%3A%20Vitals"
                + "&dueAt=2027-01-15T17%3A00&startsAt=&sectionID=sec-1")
    }

    /// Every value is percent-encoded, not only the title: a reserved character
    /// in any field must not start a new query parameter.
    @Test func everyValueIsPercentEncoded() {
        let url = NewAssignmentFormContext(
            title: "T&1", dueAt: "D&2", startsAt: "S&3", sectionID: "sec 4", draftID: "d&5",
            assignmentType: "t&6"
        ).redirectURL(notice: "n&7", error: "e&8")
        #expect(
            url
                == "/instructor/new?draftID=d%265&assignmentName=T%261&dueAt=D%262&startsAt=S%263"
                + "&sectionID=sec%204&type=t%266&notice=n%267&error=e%268")
    }

    /// A bounce keeps the type that the "+ Add" menu chose, and carries the
    /// notice and the error after it.
    @Test func theTypeNoticeAndErrorFollowTheFormFields() {
        let url = context(type: "classActivity").redirectURL(notice: "Draft saved", error: "Title & due")
        #expect(url.hasSuffix("&sectionID=sec-1&type=classActivity&notice=Draft%20saved&error=Title%20%26%20due"))
    }

    /// An empty type, notice or error is left out, not sent as a bare `key=`.
    @Test func anEmptyTypeNoticeOrErrorIsLeftOut() {
        let url = context(type: "").redirectURL(notice: "", error: "")
        #expect(!url.contains("type="))
        #expect(!url.contains("notice="))
        #expect(!url.contains("error="))
        #expect(url.hasSuffix("&sectionID=sec-1"))
    }
}
