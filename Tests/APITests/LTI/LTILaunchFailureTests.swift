// Tests/APITests/LTI/LTILaunchFailureTests.swift
//
// The table of LTI login and launch refusals (docs/lti-1-3.md "Launch"): the
// status that the error page sends, the sentence that it shows, and the line
// that the server log records. LTILaunchFlowTests drives some of these cases
// end to end; this suite checks each case in its table without a server.

import Testing
import Vapor

@testable import APIServer

@Suite struct LTILaunchFailureTests {
    /// Each refusal with the status the error page sends. A login or launch
    /// that the LMS sent badly is a 400, and a launch that does not verify is
    /// a 401. An unknown or disabled platform, and a launch that verifies but
    /// is not allowed, is a 403.
    static let statuses: [(LTILaunchFailure, HTTPResponseStatus)] = [
        (.missingLoginParameters, .badRequest),
        (.missingLaunchParameters, .badRequest),
        (.ambiguousPlatform, .badRequest),
        (.platformReportedError("access_denied"), .badRequest),
        (.deepLinkingUnsupported, .badRequest),
        (.unknownPlatform, .forbidden),
        (.platformDisabled, .forbidden),
        (.stateCookieMissing, .unauthorized),
        (.stateUnknown, .unauthorized),
        (.stateExpired, .unauthorized),
        (.tokenInvalid, .unauthorized),
        (.claimRejected(.expired), .unauthorized),
        (.nonceMismatch, .unauthorized),
        (.linkRefused, .forbidden),
        (.courseNotLinked, .forbidden),
        (.deepLinkCourseNotLinked, .forbidden),
        (.deepLinkingNotAllowed, .forbidden),
    ]

    /// Cases in one group give the same advice, so they share one sentence.
    static let reasonGroups: [[LTILaunchFailure]] = [
        [.missingLoginParameters, .missingLaunchParameters],
        [.unknownPlatform, .platformDisabled],
        [.ambiguousPlatform],
        [.platformReportedError("access_denied")],
        [.stateCookieMissing],
        [.stateUnknown, .stateExpired, .tokenInvalid, .claimRejected(.expired), .nonceMismatch],
        [.linkRefused],
        [.deepLinkingUnsupported],
        [.deepLinkingNotAllowed],
        [.courseNotLinked],
        [.deepLinkCourseNotLinked],
    ]

    @Test func eachFailureHasItsStatus() {
        for (failure, status) in Self.statuses {
            #expect(failure.status == status, "\(failure)")
        }
    }

    @Test func failuresShareASentenceOnlyWhenTheAdviceIsTheSame() {
        #expect(Self.reasonGroups.flatMap { $0 }.count == Self.statuses.count)
        for (index, group) in Self.reasonGroups.enumerated() {
            let reason = group[0].reason
            for failure in group {
                #expect(failure.reason == reason, "\(failure)")
            }
            for other in Self.reasonGroups[(index + 1)...] {
                #expect(other[0].reason != reason, "\(group[0]) and \(other[0])")
            }
        }
    }

    @Test func aSentenceGivesTheAdviceForItsCase() {
        #expect(LTILaunchFailure.stateCookieMissing.reason.contains("new window"))
        #expect(LTILaunchFailure.deepLinkingNotAllowed.reason.contains("course staff"))
        #expect(LTILaunchFailure.deepLinkCourseNotLinked.reason.contains("add Chickadee content"))
    }

    @Test func theLogLineNamesTheRuleAndItsDetail() {
        #expect(
            LTILaunchFailure.platformReportedError("access_denied").logDetail
                == "platform returned error=access_denied")
        #expect(LTILaunchFailure.claimRejected(.missingNonce).logDetail == "claim rule failed: missingNonce")
        #expect(LTILaunchFailure.stateExpired.logDetail == "stateExpired")
        #expect(LTILaunchFailure.nonceMismatch.logDetail == "nonceMismatch")
    }
}
