// Tests/APITests/Assignments/AssignmentSeedStoreTests.swift
//
// Phase 1 of issue #461 — exercises the per-(user, assignment) seed store.

import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized) final class AssignmentSeedStoreTests {

    let app: Application

    init() async throws {
        app = try await makeTestingApplication { app in
            try await configureTestDatabase(app)
        }
    }

    // MARK: - Helpers

    private func makeAssignment(courseID: UUID) async throws -> APIAssignment {
        let setupID = UUID().uuidString
        // Insert a minimal test setup so the assignment FK is satisfiable.
        let testSetup = APITestSetup(
            id: setupID,
            manifest: "{}",
            zipPath: "/tmp/\(setupID).zip",
            courseID: courseID
        )
        try await testSetup.save(on: app.db)

        let assignment = APIAssignment(
            testSetupID: setupID,
            title: "Test Assignment \(setupID.prefix(6))",
            courseID: courseID
        )
        try await assignment.save(on: app.db)
        return assignment
    }

    private func makeCourse() async throws -> APICourse {
        try await makeTestCourse(on: app, code: "TEST-\(UUID().uuidString.prefix(6))", name: "Test Course")
    }

    // MARK: - Tests

    @Test func ensureSeed_createsRowOnFirstCall() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestUser(on: app, username: "alice", passwordHash: "x")
            let course = try await makeCourse()
            let assignment = try await makeAssignment(courseID: (try course.requireID()))

            let seed = try await AssignmentSeedStore.ensureSeed(
                userID: (try user.requireID()),
                assignmentID: (try assignment.requireID()),
                on: app.db
            )

            #expect(seed.count == 2 * AssignmentSeedStore.seedByteCount)
            #expect(seed.allSatisfy { "0123456789abcdef".contains($0) })

            let rows = try await APIAssignmentPersonalizationSeed.query(on: app.db).all()
            #expect(rows.count == 1)
            #expect(rows[0].seedValue == seed)

        }
    }

    @Test func ensureSeed_isIdempotentForSamePair() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestUser(on: app, username: "bob", passwordHash: "x")
            let course = try await makeCourse()
            let assignment = try await makeAssignment(courseID: (try course.requireID()))

            let first = try await AssignmentSeedStore.ensureSeed(
                userID: (try user.requireID()), assignmentID: (try assignment.requireID()), on: app.db
            )
            let second = try await AssignmentSeedStore.ensureSeed(
                userID: (try user.requireID()), assignmentID: (try assignment.requireID()), on: app.db
            )
            let third = try await AssignmentSeedStore.ensureSeed(
                userID: (try user.requireID()), assignmentID: (try assignment.requireID()), on: app.db
            )

            #expect(first == second)
            #expect(second == third)
            let rowCount = try await APIAssignmentPersonalizationSeed.query(on: app.db).count()
            #expect(rowCount == 1)

        }
    }

    @Test func ensureSeed_differentUsersGetDifferentSeeds() async throws {
        try await withApp(app) { _ in
            let alice = try await makeTestUser(on: app, username: "alice2", passwordHash: "x")
            let bob = try await makeTestUser(on: app, username: "bob2", passwordHash: "x")
            let course = try await makeCourse()
            let assignment = try await makeAssignment(courseID: (try course.requireID()))

            let aliceSeed = try await AssignmentSeedStore.ensureSeed(
                userID: (try alice.requireID()), assignmentID: (try assignment.requireID()), on: app.db
            )
            let bobSeed = try await AssignmentSeedStore.ensureSeed(
                userID: (try bob.requireID()), assignmentID: (try assignment.requireID()), on: app.db
            )

            #expect(aliceSeed != bobSeed)
            let rowCount = try await APIAssignmentPersonalizationSeed.query(on: app.db).count()
            #expect(rowCount == 2)

        }
    }

    @Test func ensureSeed_differentAssignmentsGetDifferentSeeds() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestUser(on: app, username: "carol", passwordHash: "x")
            let course = try await makeCourse()
            let a1 = try await makeAssignment(courseID: (try course.requireID()))
            let a2 = try await makeAssignment(courseID: (try course.requireID()))

            let seed1 = try await AssignmentSeedStore.ensureSeed(
                userID: (try user.requireID()), assignmentID: (try a1.requireID()), on: app.db
            )
            let seed2 = try await AssignmentSeedStore.ensureSeed(
                userID: (try user.requireID()), assignmentID: (try a2.requireID()), on: app.db
            )

            #expect(seed1 != seed2)

        }
    }

    @Test func ensureSeed_survivesConcurrentFirstAccess() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestUser(on: app, username: "dave", passwordHash: "x")
            let course = try await makeCourse()
            let assignment = try await makeAssignment(courseID: (try course.requireID()))
            let userID = (try user.requireID())
            let assignmentID = (try assignment.requireID())
            let db = app.db

            let seeds = try await withThrowingTaskGroup(of: String.self) { group -> [String] in
                for _ in 0..<3 {
                    group.addTask {
                        try await AssignmentSeedStore.ensureSeed(
                            userID: userID, assignmentID: assignmentID, on: db
                        )
                    }
                }
                var collected: [String] = []
                for try await result in group { collected.append(result) }
                return collected
            }

            #expect(seeds.count == 3)
            #expect(Set(seeds).count == 1, "All concurrent ensureSeed calls must observe the same winner")
            let rowCount = try await APIAssignmentPersonalizationSeed.query(on: app.db).count()
            #expect(rowCount == 1, "UNIQUE(user_id, assignment_id) must collapse races to a single row")

        }
    }

    /// A pair that has a seed costs one read. Without the read first, every
    /// call would send an INSERT, fail on the UNIQUE constraint and read the
    /// seed back in the recovery path: the same seed, but a failed statement
    /// on each grading request.
    @Test func ensureSeed_forAPairWithASeedSendsOneReadAndNoInsert() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestUser(on: app, username: "erin", passwordHash: "x")
            let course = try await makeCourse()
            let assignment = try await makeAssignment(courseID: (try course.requireID()))
            let userID = try user.requireID()
            let assignmentID = try assignment.requireID()
            let first = try await AssignmentSeedStore.ensureSeed(
                userID: userID, assignmentID: assignmentID, on: app.db)

            // PostgresKit logs each statement on the logger of the database
            // it runs on (`StatementCounter.swift`).
            let log = CapturedLog()
            let db = try #require(app.databases.database(logger: log.logger, on: app.eventLoopGroup.any()))
            let second = try await AssignmentSeedStore.ensureSeed(
                userID: userID, assignmentID: assignmentID, on: db)

            #expect(second == first)
            let statements = log.matching(message: StatementCountingLogHandler.statementMessage)
                .compactMap { $0.metadata["sql"] }
            #expect(statements.count == 1, "statements: \(statements)")
            #expect(statements.allSatisfy { $0.hasPrefix("SELECT") }, "statements: \(statements)")
        }
    }

    /// An INSERT that fails for a reason other than the race (here the
    /// assignment does not exist) leaves no winner to read back, so the
    /// error goes to the caller. A seed that was never stored must not be
    /// returned: the next call would return a different one.
    @Test func ensureSeed_forAnAssignmentThatDoesNotExistThrowsAndStoresNothing() async throws {
        try await withApp(app) { _ in
            let user = try await makeTestUser(on: app, username: "frank", passwordHash: "x")
            let userID = try user.requireID()

            await #expect(throws: (any Error).self) {
                _ = try await AssignmentSeedStore.ensureSeed(
                    userID: userID, assignmentID: UUID(), on: app.db)
            }

            let rowCount = try await APIAssignmentPersonalizationSeed.query(on: app.db).count()
            #expect(rowCount == 0)
        }
    }
}

/// `AssignmentSeedStore.generateSeedHex` reads no database, so this test
/// needs no app.
@Suite struct AssignmentSeedHexTests {
    @Test func generateSeedHex_isLowercaseHexOfExpectedLength() {
        for _ in 0..<32 {
            let seed = AssignmentSeedStore.generateSeedHex()
            #expect(seed.count == 2 * AssignmentSeedStore.seedByteCount)
            #expect(
                seed.allSatisfy { "0123456789abcdef".contains($0) },
                "seed must be lowercase hex; got \(seed)")
        }
    }

    /// 32 bytes, so 64 hex characters, and each byte is drawn on its own: no
    /// two seeds are equal, no 8-byte word of a seed is one byte repeated,
    /// and every byte position takes more than one value across the seeds.
    @Test func generateSeedHex_isSixtyFourCharactersOfIndependentBytes() {
        let seeds = (0..<32).map { _ in AssignmentSeedStore.generateSeedHex() }
        #expect(seeds.allSatisfy { $0.count == 64 })
        #expect(Set(seeds).count == seeds.count, "seeds repeat: \(seeds)")
        let bytesBySeed = seeds.map { seed in
            let characters = Array(seed)
            return stride(from: 0, to: characters.count - 1, by: 2).map {
                String(characters[$0...($0 + 1)])
            }
        }
        for (seed, bytes) in zip(seeds, bytesBySeed) {
            let words = stride(from: 0, to: bytes.count, by: 8).map {
                Set(bytes[$0..<min($0 + 8, bytes.count)])
            }
            #expect(words.allSatisfy { $0.count > 1 }, "an 8-byte word repeats one byte: \(seed)")
        }
        for position in 0..<AssignmentSeedStore.seedByteCount {
            let values = Set(bytesBySeed.compactMap { $0.indices.contains(position) ? $0[position] : nil })
            #expect(values.count > 1, "byte \(position) is the same in every seed")
        }
    }
}
