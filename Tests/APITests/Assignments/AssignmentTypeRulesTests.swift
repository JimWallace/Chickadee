// Tests/APITests/Assignments/AssignmentTypeRulesTests.swift
//
// The rules the declared assignment type carries (docs/assignment-types.md,
// phase 2): an Assignment refuses browser grading, a Class activity keeps its
// activity and stays out of the LMS push and slip days, a type change checks
// the rules and writes an audit record, and create_assignment's type sets the
// grading mode. The section side (phase 3) is in `SectionPlacementTests` and
// `CourseSectionServiceTests`.

import Core
import Fluent
import Foundation
import SQLKit
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(5))) struct AssignmentTypeRulesTests {

    private static let workerManifest =
        #"{"schemaVersion":1,"gradingMode":"worker","testSuites":[],"timeLimitSeconds":10}"#
    private static let browserManifest =
        #"{"schemaVersion":1,"gradingMode":"browser","testSuites":[],"timeLimitSeconds":10}"#
    private static let activityManifest =
        #"{"schemaVersion":1,"gradingMode":"worker","testSuites":[],"activity":{"kind":"bestMetric"}}"#
    private static let notebook = #"{"cells":[],"metadata":{},"nbformat":4,"nbformat_minor":5}"#

    private func manifest(_ json: String) throws -> TestProperties {
        try #require(decodeManifest(fromJSON: json))
    }

    /// An MCP-seeded assignment on `manifest`, declared as `type`.
    private func seeded(
        on app: Application, setupID: String, manifest: String, type: AssignmentType
    ) async throws -> APIAssignment {
        let assignment = try await seedMCPAssignment(on: app, setupID: setupID, manifest: manifest)
        assignment.assignmentType = type
        try await assignment.save(on: app.db)
        return assignment
    }

    // MARK: - The pure rules

    @Test func anAssignmentRefusesBrowserGrading() throws {
        let browser = try manifest(Self.browserManifest)
        #expect(
            ManifestCoherence.typeViolations(in: browser, type: .assignment)
                == [ManifestCoherence.assignmentBrowserGradingMessage])
        #expect(ManifestCoherence.typeViolations(in: browser, type: .lab).isEmpty)
        #expect(ManifestCoherence.typeViolations(in: browser, type: nil).isEmpty)
    }

    /// A stored browser mode on an upload-only setup grades on the worker, so
    /// it breaks no type rule.
    @Test func theRuleReadsTheEffectiveGradingMode() throws {
        let uploadOnly = try manifest(
            #"{"schemaVersion":1,"gradingMode":"browser","submissionMode":"uploadOnly","testSuites":[]}"#)
        #expect(ManifestCoherence.typeViolations(in: uploadOnly, type: .assignment).isEmpty)
    }

    @Test func aClassActivityNeedsAnActivity() throws {
        #expect(
            ManifestCoherence.typeViolations(in: try manifest(Self.workerManifest), type: .classActivity)
                == [ManifestCoherence.classActivityRequiresActivityMessage])
        #expect(ManifestCoherence.typeViolations(in: try manifest(Self.activityManifest), type: .classActivity).isEmpty)
    }

    /// Bug Hunt 1 and 2 in HLTH 230-W27: a Class activity with no activity may
    /// still become an Assignment, but an Assignment may not become a Class
    /// activity before it has an activity.
    @Test func aTypeChangeIsRefusedOnlyForARuleItIntroduces() {
        #expect(
            ManifestCoherence.violation(declaring: .assignment, over: .classActivity, in: Self.workerManifest)
                == nil)
        #expect(
            ManifestCoherence.violation(declaring: .classActivity, over: .assignment, in: Self.workerManifest)
                == ManifestCoherence.classActivityRequiresActivityMessage)
        #expect(
            ManifestCoherence.violation(declaring: .assignment, over: .lab, in: Self.browserManifest)
                == ManifestCoherence.assignmentBrowserGradingMessage)
    }

    /// A copy never creates a browser-graded Assignment, and copies a Class
    /// activity with no activity as it is.
    @Test func aCopyKeepsItsTypeUnlessItWouldLeakSecretTests() throws {
        #expect(admissibleAssignmentType(.assignment, manifest: try manifest(Self.browserManifest)) == .lab)
        #expect(admissibleAssignmentType(.classActivity, manifest: try manifest(Self.workerManifest)) == .classActivity)
        #expect(admissibleAssignmentType(.lab, manifest: try manifest(Self.workerManifest)) == .lab)
        #expect(admissibleAssignmentType(nil, manifest: try manifest(Self.activityManifest)) == .classActivity)
    }

    @Test(arguments: AssignmentType.allCases)
    func everyTypeStatesItsRules(type: AssignmentType) {
        let rules = AssignmentTypeRules.rules(for: type)
        #expect(rules.count >= 4)
        let capability = MCPAssignmentTypeCapability(type)
        #expect(capability.name == type.rawValue)
        #expect(capability.defaultGradingMode == type.defaultGradingMode.rawValue)
        #expect(capability.rules == rules)
    }

    @Test func theTypeDecidesThePushAndTheSlipDays() {
        let activity = APIAssignment(testSetupID: "s", title: "Live", dueAt: nil, visibility: .open, courseID: UUID())
        activity.assignmentType = .classActivity
        #expect(activity.isExcludedFromGradePush)
        let lab = APIAssignment(testSetupID: "s", title: "Lab", dueAt: nil, visibility: .open, courseID: UUID())
        lab.assignmentType = .lab
        #expect(!lab.isExcludedFromGradePush)

        let slipDays = DashboardSlipDayData(
            policy: SlipDayPolicy.resolve(enabled: true, daysPerStudent: 2, extensionHours: 24),
            balance: 2, totalBudget: 2, spendCountBySetupID: [:])
        #expect(slipDays.claimState(forSetupID: "s", assignment: activity) == nil)
        #expect(slipDays.claimState(forSetupID: "s", assignment: lab) != nil)
    }

    // MARK: - The writers check the type

    @Test func setGradingModeRefusesBrowserOnAnAssignment() async throws {
        try await withTestApp { app in
            let assignment = try await seeded(
                on: app, setupID: "setup_rule_gm", manifest: Self.workerManifest, type: .assignment)
            await #expect(throws: MCPToolError.self) {
                _ = try await SetGradingModeTool().execute(
                    .init(assignmentPublicID: assignment.publicID, gradingMode: "browser"), mcpContext(app))
            }
            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            #expect(setup.decodedManifest()?.gradingMode == .worker)
            // The shared writer refuses it too, for the web editor's door.
            await #expect(throws: AppError.self) {
                _ = try await setManifestGradingMode(setup: setup, to: "browser", on: app.db)
            }

            assignment.assignmentType = .lab
            try await assignment.save(on: app.db)
            let out = try await SetGradingModeTool().execute(
                .init(assignmentPublicID: assignment.publicID, gradingMode: "browser"), mcpContext(app))
            #expect(out.gradingMode == "browser")
        }
    }

    @Test func aClassActivityKeepsItsActivity() async throws {
        try await withTestApp { app in
            let assignment = try await seeded(
                on: app, setupID: "setup_rule_act", manifest: Self.activityManifest, type: .classActivity)
            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            await #expect(throws: AppError.self) {
                try await ActivityAuthoring.setActivity(setup: setup, to: nil, on: app.db)
            }
            #expect(setup.decodedManifest()?.activity != nil)
        }
    }

    /// A C++ manifest that stores `notebook` and `browser` grades on the
    /// worker, because C++ is upload-only. Declaring Python makes the stored
    /// browser mode effective, which an Assignment refuses. Both language
    /// writers check it.
    @Test func theLanguageWritersRefuseToMakeBrowserGradingEffectiveOnAnAssignment() async throws {
        try await withTestApp { app in
            let manifest =
                #"{"schemaVersion":1,"language":"cpp","languageDeclared":true,"submissionMode":"notebook","#
                + #""gradingMode":"browser","testSuites":[],"timeLimitSeconds":10}"#
            let assignment = try await seeded(
                on: app, setupID: "setup_rule_lang", manifest: manifest, type: .assignment)
            let setup = try #require(try await APITestSetup.find(assignment.testSetupID, on: app.db))
            #expect(setup.decodedManifest()?.effectiveGradingMode == .worker)

            let declared = await #expect(throws: AppError.self) {
                try await declareManifestLanguage(setup: setup, to: .python, on: app.db)
            }
            #expect(declared?.reason == ManifestCoherence.assignmentBrowserGradingMessage)
            let changed = await #expect(throws: AppError.self) {
                try await changeDeclaredLanguage(setup: setup, to: .python, on: app.db)
            }
            #expect(changed?.reason == ManifestCoherence.assignmentBrowserGradingMessage)
            #expect(setup.decodedManifest()?.language == .cpp, "a refused edit writes nothing")
        }
    }

    // MARK: - The type change

    @Test func aTypeChangeChecksTheRulesAndIsAudited() async throws {
        try await withTestApp { app in
            let assignment = try await seeded(
                on: app, setupID: "setup_rule_tc", manifest: Self.workerManifest, type: .classActivity)

            // Bug Hunt's way back: a Class activity with no activity becomes an
            // Assignment.
            let out = try await UpdateAssignmentTool().execute(
                .init(assignmentPublicID: assignment.publicID, assignmentType: "assignment"), mcpContext(app))
            #expect(out.assignmentType == "assignment")

            // And not forward again before it has an activity. Nothing else in
            // the call is written.
            await #expect(throws: MCPToolError.self) {
                _ = try await UpdateAssignmentTool().execute(
                    .init(assignmentPublicID: assignment.publicID, title: "Renamed", assignmentType: "classActivity"),
                    mcpContext(app))
            }
            let stored = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(stored.assignmentType == .assignment)
            #expect(stored.title == assignment.title)

            let audits = try await APIAuditLogEntry.query(on: app.db)
                .filter(\.$action == AuditAction.assignmentTypeChanged.rawValue)
                .all()
            #expect(audits.count == 1)
            #expect(audits.first?.targetID == assignment.id?.uuidString)
            let metadata = try #require(audits.first?.metadataDictionary)
            #expect(metadata["previous"] == "classActivity")
            #expect(metadata["current"] == "assignment")
            #expect(metadata["via"] == "mcp")
        }
    }

    /// A row that stores no type records its previous type as "none", and a
    /// change to the type the row already declares writes no audit record.
    @Test func aTypeChangeRecordsNoneForNoTypeAndSkipsAnUnchangedType() async throws {
        try await withTestApp { app in
            let assignment = try await seedMCPAssignment(
                on: app, setupID: "setup_rule_none", manifest: Self.workerManifest)
            assignment.assignmentTypeRaw = nil
            try await assignment.save(on: app.db)

            let out = try await UpdateAssignmentTool().execute(
                .init(assignmentPublicID: assignment.publicID, assignmentType: "lab"), mcpContext(app))
            #expect(out.assignmentType == "lab")
            _ = try await UpdateAssignmentTool().execute(
                .init(assignmentPublicID: assignment.publicID, assignmentType: "lab"), mcpContext(app))

            let stored = try #require(try await APIAssignment.find(assignment.id, on: app.db))
            #expect(stored.declaredAssignmentType == .lab)
            let audits = try await APIAuditLogEntry.query(on: app.db)
                .filter(\.$action == AuditAction.assignmentTypeChanged.rawValue)
                .all()
            #expect(audits.count == 1, "a change to the same type writes no audit record")
            let metadata = try #require(audits.first?.metadataDictionary)
            #expect(metadata["previous"] == "none")
            #expect(metadata["current"] == "lab")
        }
    }

    /// The web Type select goes through the same check as MCP: a change the
    /// manifest allows is saved with a notice, and a change that breaks a
    /// rule redirects with the rule's sentence and writes nothing.
    @Test func theWebTypeSelectSavesOrRefusesWithTheRule() async throws {
        try await withTestApp { app in
            let cookie = try await wrLoginAsInstructor(on: app)
            let instructor = try #require(
                try await APIUser.query(on: app.db).filter(\.$username == "instructor1").first())
            try await wrEnrollUser(instructor, on: app)
            try await wrInsertSetup(id: "setup_rule_web_ok", manifest: Self.workerManifest, on: app)
            try await wrInsertSetup(id: "setup_rule_web_no", manifest: Self.browserManifest, on: app)
            let workerLab = try await wrInsertAssignment(
                testSetupID: "setup_rule_web_ok", title: "Worker Lab", isOpen: false, on: app)
            let browserLab = try await wrInsertAssignment(
                testSetupID: "setup_rule_web_no", title: "Browser Lab", isOpen: false, on: app)
            for lab in [workerLab, browserLab] {
                lab.assignmentType = .lab
                try await lab.save(on: app.db)
            }

            func post(_ assignment: APIAssignment, type: String) async throws -> String? {
                let (csrf, staffCookie) = try await csrfFields(
                    for: "/instructor/\(assignment.publicID)/edit", cookie: cookie, on: app)
                var location: String?
                try await app.asyncTest(
                    .POST, "/instructor/\(assignment.publicID)/assignment-type",
                    beforeRequest: { req in
                        req.headers.add(name: .cookie, value: staffCookie)
                        try req.content.encode(["_csrf": csrf, "assignmentType": type], as: .urlEncodedForm)
                    },
                    afterResponse: { res in
                        #expect(res.status == .seeOther)
                        location = res.headers.first(name: .location)
                    })
                return location
            }

            let saved = try #require(try await post(workerLab, type: "assignment"))
            #expect(saved.contains("notice=Assignment+type+saved"))
            let storedOK = try #require(try await APIAssignment.find(workerLab.id, on: app.db))
            #expect(storedOK.assignmentType == .assignment)

            let refused = try #require(try await post(browserLab, type: "assignment"))
            #expect(refused.contains("error="))
            #expect(!refused.contains("notice="))
            let decoded = refused.removingPercentEncoding?.replacingOccurrences(of: "+", with: " ") ?? ""
            #expect(decoded.contains("An Assignment is graded by the native worker"))
            let storedNo = try #require(try await APIAssignment.find(browserLab.id, on: app.db))
            #expect(storedNo.assignmentType == .lab, "a refused change writes nothing")

            let audits = try await APIAuditLogEntry.query(on: app.db)
                .filter(\.$action == AuditAction.assignmentTypeChanged.rawValue)
                .all()
            #expect(audits.map(\.targetID) == [workerLab.id?.uuidString])
        }
    }

    // MARK: - Creation

    @Test func createAssignmentTakesATypeThatSetsTheGradingMode() async throws {
        try await withTestApp { app in
            _ = try await seedMCPAssignment(on: app, setupID: "setup_rule_seed")
            let notebook = try JSONDecoder().decode(JSONValue.self, from: Data(Self.notebook.utf8))

            let assignment = try await CreateAssignmentTool().execute(
                .init(
                    courseCode: "CS246", title: "Assignment 5", notebook: notebook, language: "python",
                    assignmentType: "assignment"),
                mcpContext(app))
            #expect(assignment.assignmentType == "assignment")
            #expect(assignment.gradingMode == "worker")

            let activity = try await CreateAssignmentTool().execute(
                .init(
                    courseCode: "CS246", title: "Class Activity 6", notebook: notebook, language: "python",
                    assignmentType: "classActivity"),
                mcpContext(app))
            #expect(activity.assignmentType == "classActivity")
            #expect(activity.gradingMode == "worker")

            // Omitted keeps what the tool did before: a browser-graded Lab.
            let lab = try await CreateAssignmentTool().execute(
                .init(courseCode: "CS246", title: "Lab 10", notebook: notebook, language: "python"),
                mcpContext(app))
            #expect(lab.assignmentType == "lab")
            #expect(lab.gradingMode == "browser")
        }
    }

    @Test func getServerInfoListsEveryTypesRules() async throws {
        try await withTestApp { app in
            _ = try await seedMCPAssignment(on: app, setupID: "setup_rule_info")
            let info = try await GetServerInfoTool().execute(.init(), mcpContext(app))
            #expect(info.assignmentTypes.map(\.name) == AssignmentType.allCases.map(\.rawValue))
            let assignment = try #require(info.assignmentTypes.first { $0.name == "assignment" })
            #expect(!assignment.allowsBrowserGrading)
            let activity = try #require(info.assignmentTypes.first { $0.name == "classActivity" })
            #expect(activity.requiresActivity && !activity.pushesGradesToLMS && !activity.allowsSlipDays)
        }
    }

    // MARK: - The section columns

    /// A section carries no grading mode and no type: the migrated schema has
    /// neither old column (`DropSectionDefaultColumns`), and a section still
    /// saves.
    @Test func sectionsHaveNoModeOrTypeColumn() async throws {
        try await withTestApp { app in
            let courseID = try await makeTestCourse(on: app, code: "MIG_SECT").requireID()
            let section = APICourseSection(name: "Labs", sortOrder: 1, courseID: courseID)
            try await section.save(on: app.db)
            let sql = try #require(app.db as? any SQLDatabase)
            struct Row: Decodable {
                let name: String
                enum CodingKeys: String, CodingKey { case name = "column_name" }
            }
            let columns = try await sql.raw(
                """
                SELECT column_name FROM information_schema.columns \
                WHERE table_schema = current_schema() AND table_name = 'course_sections'
                """
            ).all(decoding: Row.self).map(\.name)
            #expect(columns.contains("name"))
            #expect(!columns.contains("default_grading_mode"))
            #expect(!columns.contains("default_assignment_type"))
        }
    }
}
