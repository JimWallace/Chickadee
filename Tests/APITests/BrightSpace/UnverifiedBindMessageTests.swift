// Tests/APITests/BrightSpace/UnverifiedBindMessageTests.swift
//
// The flash for a service-account org-unit bind that LEARN did not confirm.
// The course was not changed, so every message says it was not linked, and
// each names why.

import Testing

@testable import APIServer

@Suite struct UnverifiedBindMessageTests {

    @Test(arguments: [
        (BrightSpaceCourseBinding.Verification.notFound, "no such org unit"),
        (.failed("HTTP 403"), "HTTP 403"),
        (.unverified, "No LEARN key is available"),
    ])
    func theRefusalSaysTheCourseWasNotLinked(
        refusal: BrightSpaceCourseBinding.Verification, reason: String
    ) {
        let message = InstructorLMSRoutes.unverifiedBindMessage(orgUnitID: "1339195", refusal)
        #expect(message.hasPrefix("Org unit 1339195 was not linked."))
        #expect(message.contains(reason))
    }
}
