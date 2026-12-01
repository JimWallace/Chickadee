// Tests/APITests/BrightSpace/OrgUnitEnrollmentFallbackTests.swift
//
// The org-unit lookup for a key whose role may not read the org structure
// (UW's `sphs-dev` API role): a 403 from `orgstructure` falls back to the key's
// own enrollment in the org unit, which names the course when the account is
// enrolled; not enrolled, the original 403 stands; a 404 from `orgstructure`
// is still "not found" and asks nothing more; and a key that may read the org
// structure never makes the second call. Against a scripted D2L.

import Foundation
import NIOConcurrencyHelpers
import Testing
import VaporTesting

@testable import APIServer

@Suite(.timeLimit(.minutes(1)))
struct OrgUnitEnrollmentFallbackTests {

    private static let enrolled = ScriptedValenceReply(
        .ok,
        #"{"OrgUnit":{"Id":1339195,"Type":{"Id":3,"Code":"Course Offering","Name":"Course Offering"},"Name":"HLTH 230 - Winter 2027","Code":"HLTH230-1271","HomeUrl":null,"ImageUrl":null},"Access":{"IsActive":true,"StartDate":null,"EndDate":null,"CanAccess":true,"ClasslistRoleName":null,"LISRoles":[]},"PinDate":null}"#
    )

    /// Answers `orgstructure` with `orgUnit`, `myenrollments` with
    /// `enrollment`, and everything else (version discovery) with 404.
    private static func script(
        orgUnit: ScriptedValenceReply, enrollment: ScriptedValenceReply
    ) -> ScriptedValenceClient.Script {
        { _, url, _ in
            if url.contains("/orgstructure/") { return orgUnit }
            if url.contains("/enrollments/myenrollments/") { return enrollment }
            return ScriptedValenceReply(.notFound)
        }
    }

    private static func calls(_ sent: NIOLockedValueBox<[ScriptedValenceRequest]>, to path: String) -> Int {
        sent.withLockedValue { $0.filter { $0.url.contains(path) }.count }
    }

    @Test func aForbiddenLookupFallsBackToTheKeysOwnEnrollment() async throws {
        try await withScriptedValence(
            Self.script(orgUnit: ScriptedValenceReply(.forbidden), enrollment: Self.enrolled)
        ) { client, app, sent in
            let info = try await client.getOrgUnit(orgUnitID: "1339195", on: app)
            #expect(info?.identifier == "1339195")
            #expect(info?.name == "HLTH 230 - Winter 2027")
            #expect(info?.code == "HLTH230-1271")
            #expect(Self.calls(sent, to: "/enrollments/myenrollments/1339195") == 1)
        }
    }

    @Test func aForbiddenLookupForACourseTheKeyIsNotInStaysForbidden() async throws {
        try await withScriptedValence(
            Self.script(orgUnit: ScriptedValenceReply(.forbidden), enrollment: ScriptedValenceReply(.forbidden))
        ) { client, app, _ in
            let error = await #expect(throws: BrightSpaceSyncError.self) {
                _ = try await client.getOrgUnit(orgUnitID: "1339195", on: app)
            }
            #expect(error?.httpStatus == 403)
        }
    }

    @Test func aMissingOrgUnitIsNotFoundWithoutASecondCall() async throws {
        try await withScriptedValence(
            Self.script(orgUnit: ScriptedValenceReply(.notFound), enrollment: Self.enrolled)
        ) { client, app, sent in
            let info = try await client.getOrgUnit(orgUnitID: "99999", on: app)
            #expect(info == nil)
            #expect(Self.calls(sent, to: "/enrollments/myenrollments/") == 0)
        }
    }

    @Test func aKeyThatMayReadTheOrgStructureNeverAsksForItsEnrollment() async throws {
        try await withScriptedValence(
            Self.script(
                orgUnit: ScriptedValenceReply(.ok, #"{"Identifier":"1339195","Name":"HLTH 230","Code":"H230"}"#),
                enrollment: Self.enrolled)
        ) { client, app, sent in
            let info = try await client.getOrgUnit(orgUnitID: "1339195", on: app)
            #expect(info?.name == "HLTH 230")
            #expect(Self.calls(sent, to: "/enrollments/myenrollments/") == 0)
        }
    }
}
