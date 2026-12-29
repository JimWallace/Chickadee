// Tests/APITests/BrightSpace/BrightSpaceServiceAccountBindingTests.swift
//
// Binding a course to its LEARN org unit on a deployment with a service
// account, against a scripted D2L. The LEARN tab offers "Change org unit" to an
// instructor with no LEARN key there, so the bind must work, keep the course's
// sync identity, and save only an org unit that LEARN confirms: otherwise any
// instructor could point a course at another LEARN course that the service
// account can write to.

import Fluent
import Foundation
import NIOCore
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(2)))
final class BrightSpaceServiceAccountBindingTests {
    let app: Application

    init() async throws {
        app = try await makeTestApp(prefix: "chickadee-bs-service-account")
    }

    private static let appCredentials = BrightSpaceAppCredentials(
        baseURL: "https://learn.test", appID: "app-id", appKey: "app-key", debounceSecs: 90)

    private static let found = ScriptedValenceReply(
        .ok, #"{"Identifier":"1339195","Name":"HLTH 230 - Winter 2027","Code":"H230"}"#)

    /// Gives the deployment a service account, and answers the org-unit lookup
    /// with `orgUnit` and every other request with 404.
    private func installServiceAccount(answering orgUnit: ScriptedValenceReply) {
        let config = BrightSpaceSyncConfig(app: Self.appCredentials, userID: "svc", userKey: "svc-key")
        app.brightSpaceAppCredentials = Self.appCredentials
        app.brightSpaceSyncConfig = config
        app.brightSpaceClient = BrightSpaceAPIClient(config: config)
        _ = app.useScriptedValence { _, url, _ in
            url.contains("/orgstructure/") ? orgUnit : ScriptedValenceReply(.notFound)
        }
    }

    private func unconnectedInstructor(_ username: String) async throws -> UUID {
        try await makeTestUser(on: app, username: username, role: "instructor").requireID()
    }

    @Test func aConfirmedOrgUnitIsLinkedAndTheSyncIdentityLeftAlone() async throws {
        try await withApp(app) { app in
            installServiceAccount(answering: Self.found)
            let course = try await makeTestCourse(on: app, code: "SA1")
            let binder = try await unconnectedInstructor("sa_plee")

            let verification = try await BrightSpaceCourseBinding.bindOrgUnit(
                course: course, orgUnitID: "1339195", binderUUID: binder, on: app.db, application: app)

            #expect(verification == .verified(name: "HLTH 230 - Winter 2027"))
            let reloaded = try #require(try await APICourse.find(course.requireID(), on: app.db))
            #expect(reloaded.brightspaceOrgUnitID == "1339195")
            #expect(reloaded.brightspaceOrgUnitName == "HLTH 230 - Winter 2027")
            #expect(reloaded.brightspaceSyncUserID == nil)
        }
    }

    @Test func aForbiddenOrgUnitIsRefusedAndTheCourseUnchanged() async throws {
        try await withApp(app) { app in
            installServiceAccount(answering: ScriptedValenceReply(.forbidden))
            let course = try await makeTestCourse(on: app, code: "SA2")
            course.brightspaceOrgUnitID = "1341381"
            course.brightspaceOrgUnitName = "Chickadee Test Course"
            try await course.save(on: app.db)
            let binder = try await unconnectedInstructor("sa_kim")

            let error = await #expect(throws: BrightSpaceCourseBinding.BindError.self) {
                _ = try await BrightSpaceCourseBinding.bindOrgUnit(
                    course: course, orgUnitID: "1339195", binderUUID: binder, on: app.db, application: app)
            }
            let refusedAsFailedLookup: Bool =
                if case .notVerified(.failed) = error { true } else { false }
            #expect(refusedAsFailedLookup)

            let reloaded = try #require(try await APICourse.find(course.requireID(), on: app.db))
            #expect(reloaded.brightspaceOrgUnitID == "1341381")
            #expect(reloaded.brightspaceOrgUnitName == "Chickadee Test Course")
        }
    }

    @Test func aMissingOrgUnitIsRefused() async throws {
        try await withApp(app) { app in
            installServiceAccount(answering: ScriptedValenceReply(.notFound))
            let course = try await makeTestCourse(on: app, code: "SA3")
            let binder = try await unconnectedInstructor("sa_ng")

            await #expect(throws: BrightSpaceCourseBinding.BindError.notVerified(.notFound)) {
                _ = try await BrightSpaceCourseBinding.bindOrgUnit(
                    course: course, orgUnitID: "99999", binderUUID: binder, on: app.db, application: app)
            }
            let reloaded = try #require(try await APICourse.find(course.requireID(), on: app.db))
            #expect(reloaded.brightspaceOrgUnitID == nil)
        }
    }

    @Test func anUnconnectedBinderLeavesADesignatedInstructorInPlace() async throws {
        try await withApp(app) { app in
            installServiceAccount(answering: Self.found)
            let course = try await makeTestCourse(on: app, code: "SA4")
            let designated = UUID()
            course.brightspaceSyncUserID = designated
            try await course.save(on: app.db)
            let binder = try await unconnectedInstructor("sa_ross")

            _ = try await BrightSpaceCourseBinding.bindOrgUnit(
                course: course, orgUnitID: "1339195", binderUUID: binder, on: app.db, application: app)

            let reloaded = try #require(try await APICourse.find(course.requireID(), on: app.db))
            #expect(reloaded.brightspaceOrgUnitID == "1339195")
            #expect(reloaded.brightspaceSyncUserID == designated)
        }
    }

    @Test func aConnectedBinderStillBecomesTheSyncIdentity() async throws {
        try await withApp(app) { app in
            installServiceAccount(answering: Self.found)
            let course = try await makeTestCourse(on: app, code: "SA5")
            let binder = try await unconnectedInstructor("sa_diaz")
            try await BrightSpaceCredentialStore.save(
                valenceUserID: "u", valenceUserKey: "k", identityName: "Prof Diaz",
                capturedByUserID: binder, userID: binder, on: app.db)

            _ = try await BrightSpaceCourseBinding.bindOrgUnit(
                course: course, orgUnitID: "1339195", binderUUID: binder, on: app.db, application: app)

            let reloaded = try #require(try await APICourse.find(course.requireID(), on: app.db))
            #expect(reloaded.brightspaceSyncUserID == binder)
        }
    }
}
