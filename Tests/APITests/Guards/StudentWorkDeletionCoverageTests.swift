// Tests/APITests/Guards/StudentWorkDeletionCoverageTests.swift
//
// Deleting an assignment or a course leaves no row that points at what it
// deleted. Many tables key a row by `test_setup_id`, `submission_id` or
// `assignment_id` with no foreign key, so only `SetupRowDeletion` removes them,
// and before this guard nine such tables were missed: their rows kept a
// student's ID and submission after the admin was told "Deleted ... and all
// its data".
//
// The tables come from the catalog, not from a list here. The test puts one
// row keyed to the doomed assignment into every table that has a key column,
// runs the real delete, and counts what is left. A new table is covered the
// day it is migrated: it fails here until the delete removes its rows, or it
// is named in `keptOnPurpose` with the reason.

import ChickadeeTestSupport
import Core
import Fluent
import Foundation
import SQLKit
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(5)))
struct StudentWorkDeletionCoverageTests {

    /// Which delete runs, and which key columns must then match no row.
    enum Path: String, CaseIterable, Sendable, CustomStringConvertible {
        case assignment
        case course

        var description: String { rawValue }

        /// The columns that name what this delete removes. The course delete
        /// also removes everything keyed to the course.
        var keyColumns: [String] {
            switch self {
            case .assignment: return ["test_setup_id", "submission_id", "assignment_id"]
            case .course: return ["test_setup_id", "submission_id", "assignment_id", "course_id"]
            }
        }

        /// Tables whose rows outlive this delete by design, with the reason.
        /// An entry for a table that no longer exists, or no longer has a
        /// key column, fails the test.
        var keptOnPurpose: [String: String] {
            switch self {
            case .assignment:
                return [
                    // Content history outlives the assignment delete
                    // (CreateAssignmentVersions); the course delete removes it.
                    "assignment_versions": "content history, removed with the course",
                    // A grade push log is history (CreateBrightSpaceSyncLog).
                    "brightspace_sync_log": "grade push history",
                ]
            case .course:
                return [
                    // Kept even after a course purge
                    // (docs/operational-diagnostics.md, BrightSpace sync log).
                    "brightspace_sync_log": "grade push history",
                    // The admin audit trail records the delete itself.
                    "audit_log": "audit trail",
                ]
            }
        }
    }

    /// The rows that every seeded row may point at.
    struct Fixture {
        let course: APICourse
        let assignment: APIAssignment
        let setupID: String
        let submissionID: String

        /// The value each key column takes in a seeded row, as a SQL literal.
        /// Every value is a test-owned UUID or ID, so it needs no escaping.
        func keyLiteral(for column: String) throws -> String? {
            switch column {
            case "test_setup_id": return "'\(setupID)'"
            case "submission_id": return "'\(submissionID)'"
            case "assignment_id": return "'\(try assignment.requireID().uuidString)'"
            case "course_id": return "'\(try course.requireID().uuidString)'"
            default: return nil
            }
        }

        /// Tables keyed by something other than a key column, and the values
        /// that key a seeded row the way the server keys a real one. The award
        /// ledger names its owner by level: an assignment-level award's
        /// owner is the setup (`AchievementAwardStore`).
        func ownerLiterals(for table: String) -> [String: String] {
            switch table {
            case "achievement_awards":
                return ["level": "'\(AchievementLevel.assignment.rawValue)'", "owner_id": "'\(setupID)'"]
            default:
                return [:]
            }
        }
    }

    /// The tables the fixture writes through the models, which the seeding
    /// leaves alone.
    static let fixtureTables: Set<String> = ["courses", "users", "test_setups", "assignments", "submissions"]

    @Test(arguments: Path.allCases)
    func theDeleteLeavesNoRowKeyedToWhatItDeleted(path: Path) async throws {
        try await withTestApp(prefix: "chickadee-deletion-coverage") { app in
            let fixture = try await makeFixture(on: app)
            let catalog = try await SchemaCatalog.load(on: app.db)
            let keyed = keyedTables(in: catalog, path: path)
            #expect(keyed.count > 20, "sanity: the catalog names the setup-keyed tables")

            let stale = Set(path.keptOnPurpose.keys).subtracting(keyed)
            #expect(stale.isEmpty, "keptOnPurpose names tables with no key column: \(stale.sorted())")

            try await seedOneRowPerTable(catalog: catalog, fixtures: [fixture], on: app.db)

            switch path {
            case .assignment:
                _ = try await app.db.transaction { db in
                    try await AssignmentDeletion.deleteRows(of: fixture.assignment, on: db)
                }
            case .course:
                _ = try await app.db.transaction { db in
                    try await CoursePurge.deleteRows(
                        of: fixture.course, setupsDirectory: app.testSetupsDirectory, on: db)
                }
            }

            var leftBehind: [String] = []
            for table in keyed.sorted() where path.keptOnPurpose[table] == nil {
                let count = try await countRows(
                    in: table, keyedBy: path, catalog: catalog, fixture: fixture, on: app.db)
                if count > 0 { leftBehind.append("\(table) (\(count))") }
            }
            #expect(
                leftBehind.isEmpty,
                """
                the \(path) delete left rows that name what it deleted: \(leftBehind). \
                Delete them in SetupRowDeletion, or add the table to keptOnPurpose with the reason.
                """)
        }
    }

    /// The test above shows that each delete reaches every table. This one
    /// shows that each delete stays inside its own course: every table with
    /// a key column also holds one row keyed to an assignment of another
    /// course, and that row stays. (A sibling assignment in the same course is
    /// not covered here.) A mutation run (batch 132) found that a delete in
    /// `SetupRowDeletion` with no filter, which removes the rows of every
    /// setup, passed every test of the deletes.
    @Test(arguments: Path.allCases)
    func theDeleteKeepsEveryRowOfAnotherCourse(path: Path) async throws {
        try await withTestApp(prefix: "chickadee-deletion-scope") { app in
            let fixture = try await makeFixture(on: app)
            let other = try await makeFixture(on: app, tag: "other", archived: false)
            let catalog = try await SchemaCatalog.load(on: app.db)
            let keyed = keyedTables(in: catalog, path: path)
            // The other course goes first: a foreign key to a seeded table
            // with no key column takes that table's first row, which is then
            // its own. Fixture tables such as `users` are not seeded here.
            try await seedOneRowPerTable(catalog: catalog, fixtures: [other, fixture], on: app.db)

            var before: [String: Int] = [:]
            for table in keyed.sorted() {
                before[table] = try await countRows(
                    in: table, keyedBy: path, catalog: catalog, fixture: other, on: app.db)
            }
            #expect(before.values.allSatisfy { $0 > 0 }, "sanity: each table holds a row of the other course")

            switch path {
            case .assignment:
                _ = try await app.db.transaction { db in
                    try await AssignmentDeletion.deleteRows(of: fixture.assignment, on: db)
                }
            case .course:
                _ = try await app.db.transaction { db in
                    try await CoursePurge.deleteRows(
                        of: fixture.course, setupsDirectory: app.testSetupsDirectory, on: db)
                }
            }

            var removed: [String] = []
            for table in keyed.sorted() {
                let count = try await countRows(
                    in: table, keyedBy: path, catalog: catalog, fixture: other, on: app.db)
                if count != before[table] { removed.append("\(table) (\(before[table] ?? 0) -> \(count))") }
            }
            #expect(
                removed.isEmpty,
                "the \(path) delete removed rows of another course: \(removed). Filter each delete by its keys.")
        }
    }

    /// The test above calls `CoursePurge` directly and seeds one course. This
    /// one deletes through the real admin route, with rows in the two tables
    /// that are keyed with no foreign key to the course (class item coverage
    /// by setup, dataset deals by assignment) for two courses: the deleted
    /// course's rows go, and the other course's rows stay.
    @Test func theCourseDeleteRouteKeepsAnotherCoursesRows() async throws {
        try await withTestApp(prefix: "chickadee-delete-course-route") { app in
            let cookie = try await loginAsAdmin("delete_route_admin", on: app)
            let student = try await makeTestUser(on: app, username: "delete_route_student", role: "student")
            let studentID = try student.requireID()
            let doomed = try await makeTestCourse(on: app, code: "DEL201", name: "Doomed", archived: true)
            // Past the 365-day retention window, so deletion is permitted.
            doomed.archivedAt = Date().addingTimeInterval(-400 * 86_400)
            try await doomed.save(on: app.db)
            let doomedID = try doomed.requireID()
            let kept = try await makeTestCourse(on: app, code: "DEL202", name: "Kept")
            let keptID = try kept.requireID()

            var assignmentIDs: [UUID] = []
            for (courseID, setupID) in [(doomedID, "setup_route_doomed"), (keptID, "setup_route_kept")] {
                try await makeTestSetup(on: app, id: setupID, courseID: courseID)
                let assignment = try await makeTestAssignment(on: app, testSetupID: setupID, courseID: courseID)
                let assignmentID = try assignment.requireID()
                assignmentIDs.append(assignmentID)
                try await APIClassItemCoverage(
                    testSetupID: setupID, item: "variant_1", userID: studentID, submissionID: "sub_\(setupID)"
                ).create(on: app.db)
                try await APIDatasetDeal(assignmentID: assignmentID, userID: studentID, dealNumber: 0)
                    .create(on: app.db)
            }

            let path = "/admin/courses/\(doomedID.uuidString)"
            let (token, boundCookie) = try await csrfFields(for: path, cookie: cookie, on: app)
            try await app.asyncTest(
                .POST, "\(path)/delete",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: boundCookie)
                    try req.content.encode(["_csrf": token], as: .urlEncodedForm)
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                })

            #expect(try await APICourse.find(doomedID, on: app.db) == nil)
            #expect(try await APICourse.find(keptID, on: app.db) != nil)
            let coverage = try await APIClassItemCoverage.query(on: app.db).all().map(\.testSetupID)
            #expect(coverage == ["setup_route_kept"])
            let deals = try await APIDatasetDeal.query(on: app.db).all().map(\.assignmentID)
            #expect(deals == [assignmentIDs[1]])
        }
    }

    // MARK: - Helpers

    /// A course with one assignment and one submission. `tag` names a second
    /// fixture in the same app.
    private func makeFixture(on app: Application, tag: String = "", archived: Bool = true) async throws -> Fixture {
        let suffix = tag.isEmpty ? "" : "_\(tag)"
        let course = try await makeTestCourse(on: app, code: tag.isEmpty ? "DEL101" : "DEL102", archived: archived)
        let courseID = try course.requireID()
        let setupID = "setup_deletion_coverage\(suffix)"
        try await makeTestSetup(on: app, id: setupID, courseID: courseID)
        let assignment = try await makeTestAssignment(on: app, testSetupID: setupID, courseID: courseID)
        let student = try await makeTestStudent(on: app, username: "deletion_coverage_student\(suffix)")
        let submission = try await makeTestSubmission(
            on: app, id: "sub_deletion_coverage\(suffix)", setupID: setupID, userID: try student.requireID())
        return Fixture(
            course: course, assignment: assignment, setupID: setupID, submissionID: try submission.requireID())
    }

    /// Every table with a column that this delete's keys name.
    private func keyedTables(in catalog: SchemaCatalog, path: Path) -> Set<String> {
        Set(catalog.columns.filter { path.keyColumns.contains($0.name) }.map(\.table))
    }

    /// Inserts one row per fixture into every table with any key column,
    /// outside the fixtures' own tables. Each key column gets the fixture's
    /// value; each other required column a foreign-key target from the
    /// fixture or a filler of its type. A table whose target table is still
    /// empty waits for a later pass.
    private func seedOneRowPerTable(
        catalog: SchemaCatalog, fixtures: [Fixture], on db: any Database
    ) async throws {
        let sql = try #require(db as? any SQLDatabase)
        let allKeys = Path.course.keyColumns
        var pending = Set(catalog.columns.filter { allKeys.contains($0.name) }.map(\.table))
            .subtracting(Self.fixtureTables)
        // A required foreign key whose table holds no key column (an LTI
        // platform, a group set) needs a row of its own to point at.
        var frontier = pending
        while let table = frontier.popFirst() {
            for target in requiredTargets(of: table, in: catalog)
            where !pending.contains(target) && !Self.fixtureTables.contains(target) {
                pending.insert(target)
                frontier.insert(target)
            }
        }
        var seeded: Set<String> = Self.fixtureTables
        for _ in 0..<8 where !pending.isEmpty {
            for table in pending.sorted() {
                let targets = requiredTargets(of: table, in: catalog)
                guard targets.allSatisfy({ seeded.contains($0) || $0 == table }) else { continue }
                for fixture in fixtures {
                    try await insertRow(into: table, catalog: catalog, fixture: fixture, on: sql)
                }
                seeded.insert(table)
                pending.remove(table)
            }
        }
        if !pending.isEmpty {
            throw IssueRecorded("could not seed (their foreign-key targets stay empty): \(pending.sorted())")
        }
    }

    /// The tables that a row of `table` must point at.
    private func requiredTargets(of table: String, in catalog: SchemaCatalog) -> [String] {
        catalog.columns(of: table)
            .filter { !$0.isNullable && !$0.hasDefault }
            .compactMap { catalog.foreignKey(on: table, column: $0.name)?.referencedTable }
    }

    private func insertRow(
        into table: String, catalog: SchemaCatalog, fixture: Fixture, on sql: any SQLDatabase
    ) async throws {
        var names: [String] = []
        var values: [String] = []
        for column in catalog.columns(of: table) {
            let value: String
            if let key = try fixture.keyLiteral(for: column.name) {
                value = key
            } else if let owner = fixture.ownerLiterals(for: table)[column.name] {
                value = owner
            } else if column.isNullable || column.hasDefault {
                continue
            } else if let target = catalog.foreignKey(on: table, column: column.name)?.referencedTable {
                value = try targetRow(in: target, catalog: catalog, fixture: fixture)
            } else {
                value = try filler(for: column)
            }
            names.append("\"\(column.name)\"")
            values.append(value)
        }
        let statement =
            "INSERT INTO \"\(table)\" (\(names.joined(separator: ", "))) VALUES (\(values.joined(separator: ", ")))"
        do {
            try await sql.raw("\(unsafeRaw: statement)").run()
        } catch {
            throw IssueRecorded("seeding \(table) failed: \(String(reflecting: error))\n\(statement)")
        }
    }

    /// A row of `target` for a required foreign key: the fixture's own row
    /// when `target` has a key column, so that a second fixture's row never
    /// points at the first fixture's rows; the first row inserted otherwise
    /// (`ctid` order, which is insertion order in a table that has had no
    /// update or delete).
    private func targetRow(in target: String, catalog: SchemaCatalog, fixture: Fixture) throws -> String {
        let anyRow = "(SELECT id FROM \"\(target)\" ORDER BY ctid LIMIT 1)"
        let conditions = try catalog.columns(of: target).compactMap { column in
            try fixture.keyLiteral(for: column.name).map { "\"\(column.name)\" = \($0)" }
        }
        guard !conditions.isEmpty else { return anyRow }
        let ownRow = "(SELECT id FROM \"\(target)\" WHERE \(conditions.joined(separator: " OR ")) LIMIT 1)"
        return "COALESCE(\(ownRow), \(anyRow))"
    }

    /// A value of the column's type, unique enough not to meet a unique
    /// constraint.
    private func filler(for column: CatalogColumn) throws -> String {
        switch column.type {
        case "text", "character varying":
            return "'seed_\(UUID().uuidString.prefix(8).lowercased())'"
        case "uuid": return "gen_random_uuid()"
        case "bigint", "integer", "smallint", "double precision", "numeric", "real": return "0"
        case "boolean": return "false"
        case "timestamp with time zone", "timestamp without time zone", "date": return "now()"
        case "jsonb", "json": return "'{}'"
        default:
            throw IssueRecorded("no filler for \(column.qualified) of type \(column.type); add one here")
        }
    }

    private func countRows(
        in table: String, keyedBy path: Path, catalog: SchemaCatalog, fixture: Fixture, on db: any Database
    ) async throws -> Int {
        let sql = try #require(db as? any SQLDatabase)
        let present = Set(catalog.columns(of: table).map(\.name))
        let conditions = try path.keyColumns.filter(present.contains).compactMap { column in
            try fixture.keyLiteral(for: column).map { "\"\(column)\" = \($0)" }
        }
        let statement =
            "SELECT count(*) AS n FROM \"\(table)\" WHERE \(conditions.joined(separator: " OR "))"
        let row = try #require(try await sql.raw("\(unsafeRaw: statement)").first())
        return try row.decode(column: "n", as: Int.self)
    }
}
