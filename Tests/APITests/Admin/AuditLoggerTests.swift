// Tests/APITests/Admin/AuditLoggerTests.swift
//
// `AuditLogger` is the one place that writes an audit row. Other suites see
// its rows through a route, an MCP tool or the course activity view
// (`CourseTimelineTests`, `MCPAuditFailClosedTests`). These tests call it
// directly, with a context whose actor, address and user agent they choose,
// and read the stored row back: each column, the precedence of each
// override, the course scope, the metadata merge and the two helpers.
// `AuditLoggerFailureTests`, at the end of this file, covers the two failure
// paths. It drops the `audit_log` table, so it needs a schema of its own.

import Core
import Fluent
import Foundation
import Logging
import Testing
import Vapor

@testable import APIServer

/// An `AuditContext` whose actor, address, user agent and logger the test sets.
private struct StubAuditContext: AuditContext {
    let application: Application
    var auditActor: APIUser?
    var auditRemoteAddress: String?
    var auditUserAgent: String?
    var logger: Logger

    var db: any Database { application.db }
    var actingUserID: UUID? { auditActor?.id }

    init(
        _ application: Application, actor: APIUser? = nil, remoteAddress: String? = nil,
        userAgent: String? = nil, logger: Logger? = nil
    ) {
        self.application = application
        self.auditActor = actor
        self.auditRemoteAddress = remoteAddress
        self.auditUserAgent = userAgent
        self.logger = logger ?? application.logger
    }
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct AuditLoggerTests {

    private static func onlyRow(_ action: AuditAction, on app: Application) async throws -> APIAuditLogEntry {
        let rows = try await APIAuditLogEntry.query(on: app.db)
            .filter(\.$action == action.rawValue)
            .all()
        #expect(rows.count == 1)
        return try #require(rows.first)
    }

    // MARK: - record

    /// Each argument and each field of the context reaches its own column.
    @Test func aRowStoresTheContextAndEveryArgument() async throws {
        try await withTestApp { app in
            let actor = try await makeTestUser(on: app, username: "audit_actor", role: "instructor")
            let context = StubAuditContext(
                app, actor: actor, remoteAddress: "203.0.113.7", userAgent: "probe-agent/1.0")

            await AuditLogger.record(
                action: .userDeleted, targetType: .user, targetID: "target-1",
                metadata: ["reason": "test"], on: context)

            let row = try await Self.onlyRow(.userDeleted, on: app)
            #expect(row.actorUserID == actor.id)
            #expect(row.actorUsername == "audit_actor")
            #expect(row.remoteAddr == "203.0.113.7")
            #expect(row.userAgent == "probe-agent/1.0")
            #expect(row.targetType == AuditTargetType.user.rawValue)
            #expect(row.targetID == "target-1")
            #expect(row.metadataDictionary == ["reason": "test"])
            #expect(row.courseID == nil)
        }
    }

    /// An actor override names the row's actor in place of the context's user.
    @Test func anActorOverrideReplacesTheContextUser() async throws {
        try await withTestApp { app in
            let sessionUser = try await makeTestUser(on: app, username: "audit_session")
            let override = try await makeTestUser(on: app, username: "audit_override")

            await AuditLogger.record(
                action: .userDeleted, actorOverride: override,
                on: StubAuditContext(app, actor: sessionUser))

            let row = try await Self.onlyRow(.userDeleted, on: app)
            #expect(row.actorUserID == override.id)
            #expect(row.actorUsername == "audit_override")
        }
    }

    /// A username override names the row's actor in place of the actor's
    /// own username. The actor's ID stays.
    @Test func aUsernameOverrideReplacesTheActorsUsername() async throws {
        try await withTestApp { app in
            let actor = try await makeTestUser(on: app, username: "audit_named")

            await AuditLogger.record(
                action: .userDeleted, actorUsernameOverride: "audit_named-MCP",
                on: StubAuditContext(app, actor: actor))

            let row = try await Self.onlyRow(.userDeleted, on: app)
            #expect(row.actorUserID == actor.id)
            #expect(row.actorUsername == "audit_named-MCP")
        }
    }

    /// An explicit course ID scopes the row, with or without the metadata
    /// key, and it wins over a metadata key that names another course.
    @Test(arguments: [false, true])
    func anExplicitCourseIDWinsOverTheMetadataKey(withMetadataKey: Bool) async throws {
        try await withTestApp { app in
            let explicit = try await makeTestCourse(on: app, code: "AUDEXP").requireID()
            let other = try await makeTestCourse(on: app, code: "AUDOTH").requireID()
            let metadata = withMetadataKey ? ["course_id": other.uuidString] : nil

            await AuditLogger.record(
                action: .userDeleted, metadata: metadata, courseID: explicit, on: StubAuditContext(app))

            let row = try await Self.onlyRow(.userDeleted, on: app)
            #expect(row.courseID == explicit)
        }
    }

    // MARK: - recordReturning

    /// The returned entry is the stored row.
    @Test func recordReturningReturnsTheStoredRow() async throws {
        try await withTestApp { app in
            let returned = try #require(
                await AuditLogger.recordReturning(action: .userDeleted, on: StubAuditContext(app)))

            let row = try await Self.onlyRow(.userDeleted, on: app)
            #expect(returned.id == row.id)
        }
    }

    // MARK: - updateMetadata

    /// The merge keeps the old keys, takes the new value for a key in both,
    /// and saves the row.
    @Test func updateMetadataMergesAndSaves() async throws {
        try await withTestApp { app in
            let context = StubAuditContext(app)
            let entry = try #require(
                await AuditLogger.recordReturning(
                    action: .userDeleted, metadata: ["tool": "probe", "outcome": "pending"], on: context))

            await AuditLogger.updateMetadata(entry, merging: ["outcome": "success"], on: context)

            let row = try await Self.onlyRow(.userDeleted, on: app)
            #expect(row.metadataDictionary == ["tool": "probe", "outcome": "success"])
        }
    }

    // MARK: - The helpers

    /// The dataset helper sets the dataset's slug, name and course after the
    /// caller's metadata, so a caller key of the same name cannot change them.
    @Test func theDatasetHelperKeysWinOverTheCallersMetadata() async throws {
        try await withTestApp { app in
            let courseID = try await makeTestCourse(on: app, code: "AUDDS").requireID()
            let other = try await makeTestCourse(on: app, code: "AUDDS2").requireID()
            let dataset = APICourseDataset(
                courseID: courseID, slug: "ward-cases", name: "Ward cases", currentVersion: 1, format: .csv)
            try await dataset.save(on: app.db)

            await AuditLogger.recordDatasetWrite(
                .datasetCreated, dataset: dataset,
                metadata: [
                    "dataset": "other", "title": "Other", "course_id": other.uuidString, "version": "1",
                ],
                on: StubAuditContext(app))

            let row = try await Self.onlyRow(.datasetCreated, on: app)
            #expect(
                row.metadataDictionary == [
                    "dataset": "ward-cases", "title": "Ward cases", "course_id": courseID.uuidString,
                    "version": "1",
                ])
            #expect(row.targetType == AuditTargetType.dataset.rawValue)
            #expect(row.targetID == dataset.id?.uuidString)
            #expect(row.courseID == courseID)
        }
    }

    /// The assignment helper names the assignment and its course in the
    /// metadata, keeps the caller's keys, and targets the assignment.
    @Test func theAssignmentHelperNamesTheAssignmentAndItsCourse() async throws {
        try await withTestApp { app in
            let courseID = try await makeTestCourse(on: app, code: "AUDAS").requireID()
            try await makeTestSetup(on: app, id: "audit_setup", courseID: courseID)
            let assignment = try await makeTestAssignment(
                on: app, testSetupID: "audit_setup", courseID: courseID, title: "Audited lab")

            await AuditLogger.recordAssignmentLifecycle(
                .assignmentCreated, assignment: assignment, metadata: ["title": "Audited lab"],
                on: StubAuditContext(app))

            let row = try await Self.onlyRow(.assignmentCreated, on: app)
            #expect(
                row.metadataDictionary == [
                    "assignment": assignment.publicID, "course_id": courseID.uuidString, "title": "Audited lab",
                ])
            #expect(row.targetType == AuditTargetType.assignment.rawValue)
            #expect(row.targetID == assignment.id?.uuidString)
            #expect(row.courseID == courseID)
        }
    }
}

// MARK: - Failure paths

/// The write and the update fail because the test drops the `audit_log`
/// table. That changes the schema, so this suite is in
/// `SchemaMutatingSuites` and gets a schema of its own.
@Suite(.serialized, .timeLimit(.minutes(2))) struct AuditLoggerFailureTests {

    /// A write that fails returns nil and logs an error that names the action.
    @Test func aFailedWriteReturnsNilAndLogsTheAction() async throws {
        try await withTestApp { app in
            let capture = CapturedLog()
            try await app.db.schema("audit_log").delete()

            let returned = await AuditLogger.recordReturning(
                action: .userDeleted, on: StubAuditContext(app, logger: capture.logger))

            #expect(returned == nil)
            #expect(
                capture.messages(at: .error, containing: "audit_log write failed for action=user.deleted")
                    .count == 1)
        }
    }

    /// An update that fails is logged, and does not throw.
    @Test func aFailedMetadataUpdateIsLogged() async throws {
        try await withTestApp { app in
            let capture = CapturedLog()
            let entry = try #require(
                await AuditLogger.recordReturning(action: .userDeleted, on: StubAuditContext(app)))
            try await app.db.schema("audit_log").delete()

            await AuditLogger.updateMetadata(
                entry, merging: ["outcome": "success"], on: app.db, logger: capture.logger)

            #expect(capture.messages(at: .error, containing: "audit_log metadata update failed").count == 1)
        }
    }
}
