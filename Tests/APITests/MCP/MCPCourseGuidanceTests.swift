// Tests/APITests/MCP/MCPCourseGuidanceTests.swift
//
// The authoring-voice guide embedded in the content server's initialize
// instructions, and the per-course guidance layered on top for the connecting
// account: which enrollments contribute (authoring authority only, admins via
// any enrollment), which never do (student role, archived, unset/blank text),
// and the composed shape an agent actually receives from `initialize`.

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct MCPCourseGuidanceTests {
    // MARK: - House authoring-voice block (pure)

    @Test func instructionsCarryTheAuthoringVoiceGuide() {
        let text = MCPServerInstructions.text
        // Appended to the operational guide, never replacing it.
        #expect(text.hasPrefix(MCPServerInstructions.operationalGuide))
        #expect(text.hasSuffix(MCPServerInstructions.authoringVoice))
        #expect(text.contains("Authoring voice for Chickadee assignments"))
        // Load-bearing rules survive verbatim.
        #expect(text.contains("Do not narrate the student's experience of the task, and do not cheerlead."))
        #expect(text.contains("Prohibited in instructional text:"))
        #expect(text.contains("- Exclamation marks."))
        #expect(text.contains("- Emoji."))
        // The warmth-in-difficulty nuance is intact — the guide must not be
        // reduced to "be formal".
        #expect(text.contains("Warmth belongs in how difficulty is"))
        #expect(text.contains("not stiff or joyless"))
    }

    @Test func customizedCoursesComposeLabelledBlocks() {
        let composed = MCPServerInstructions.text(withCourseGuidance: [
            MCPCourseGuidance(courseCode: "CS136", text: "Use metric units.", isCustomized: true),
            MCPCourseGuidance(
                courseCode: "HLTH204", text: "Prefer health-data examples.", isCustomized: true),
        ])
        #expect(composed.hasPrefix(MCPServerInstructions.text))
        #expect(composed.contains("Course-specific authoring voice"))
        #expect(composed.contains("Course CS136:\nUse metric units."))
        #expect(composed.contains("Course HLTH204:\nPrefer health-data examples."))
        // The course guide replaces the house guide for that course, rather
        // than stacking on top of it.
        #expect(composed.contains("in place of the house guide"))
    }

    @Test func inheritingCoursesAddNothingToTheInstructions() {
        // A course still on the default is already covered by the house guide
        // inside `text` — repeating it per course would only bloat initialize.
        let composed = MCPServerInstructions.text(withCourseGuidance: [
            MCPCourseGuidance(
                courseCode: "CS136", text: MCPServerInstructions.authoringVoice, isCustomized: false)
        ])
        #expect(composed == MCPServerInstructions.text)
    }

    @Test func emptyGuidanceLeavesInstructionsByteIdentical() {
        #expect(MCPServerInstructions.text(withCourseGuidance: []) == MCPServerInstructions.text)
    }

    @Test func composedInstructionsAreTheHouseTextTheHeaderAndEachBlockInOrder() {
        let composed = MCPServerInstructions.text(withCourseGuidance: [
            MCPCourseGuidance(courseCode: "ZOO200", text: "Name each species.", isCustomized: true),
            MCPCourseGuidance(courseCode: "INHERIT1", text: "Not shown.", isCustomized: false),
            MCPCourseGuidance(courseCode: "ART100", text: "Cite each image.", isCustomized: true),
        ])
        let header = """
            Course-specific authoring voice

            The courses below have replaced the authoring-voice guide above with their own. \
            When authoring content for one of these courses, follow that course's guide in \
            place of the house guide; the house guide still governs every other course.
            """
        let expected = [
            MCPServerInstructions.text,
            header,
            "Course ZOO200:\nName each species.",
            "Course ART100:\nCite each image.",
        ].joined(separator: "\n\n")
        #expect(composed == expected)
    }

    /// The course segment is the course's URL key, so two offerings of one
    /// code stay apart: a course with a term is named with that term.
    @Test func guidanceNamesACourseWithATermByItsURLKey() throws {
        let term = try #require(AcademicTerm(year: 2026, season: .fall))
        let course = APICourse(code: "CS136", name: "CS136", term: term)
        course.mcpInstructions = "Use metric units."

        #expect(
            mcpCourseGuidance(for: [course]) == [
                MCPCourseGuidance(courseCode: "CS136-F26", text: "Use metric units.", isCustomized: true)
            ])
    }

    // MARK: - Guidance resolution (DB)

    @Test func staffCoursesWithTextContributeGuidanceInCodeOrder() async throws {
        try await withTestApp { app in
            let user = try await makeTestUser(on: app, username: "guidance_user")
            let userID = try user.requireID()

            // Instructor course with text — later code, sorts second.
            let chem = try await makeTestCourse(on: app, code: "ZCHEM301")
            chem.mcpInstructions = "Cite lab-safety rules."
            try await chem.save(on: app.db)
            try await makeTestEnrollment(on: app, userID: userID, courseID: try chem.requireID(), role: .instructor)

            // TA course with text — earlier code, sorts first; stored text is
            // trimmed on the way out.
            let cs = try await makeTestCourse(on: app, code: "ACS101")
            cs.mcpInstructions = "  Address students in the plural.  "
            try await cs.save(on: app.db)
            try await makeTestEnrollment(on: app, userID: userID, courseID: try cs.requireID(), role: .ta)

            let guidance = try await mcpCourseGuidance(forSubject: "guidance_user", db: app.db)
            #expect(
                guidance == [
                    MCPCourseGuidance(
                        courseCode: "ACS101", text: "Address students in the plural.",
                        isCustomized: true),
                    MCPCourseGuidance(
                        courseCode: "ZCHEM301", text: "Cite lab-safety rules.", isCustomized: true),
                ])
        }
    }

    @Test func uncustomizedAuthorableCoursesResolveToTheDefault() async throws {
        try await withTestApp { app in
            let user = try await makeTestUser(on: app, username: "guidance_user")
            let userID = try user.requireID()

            // No text at all, and whitespace-only text, both mean "inheriting".
            let unset = try await makeTestCourse(on: app, code: "UNSET1")
            try await makeTestEnrollment(on: app, userID: userID, courseID: try unset.requireID(), role: .instructor)
            let blank = try await makeTestCourse(on: app, code: "BLANK1")
            blank.mcpInstructions = "   \n  "
            try await blank.save(on: app.db)
            try await makeTestEnrollment(on: app, userID: userID, courseID: try blank.requireID(), role: .instructor)

            let guidance = try await mcpCourseGuidance(forSubject: "guidance_user", db: app.db)
            #expect(guidance.count == 2)
            #expect(guidance.allSatisfy { !$0.isCustomized })
            #expect(guidance.allSatisfy { $0.text == MCPServerInstructions.authoringVoice })
        }
    }

    @Test func coursesWithoutAuthoringAuthorityResolveToNothing() async throws {
        try await withTestApp { app in
            let user = try await makeTestUser(on: app, username: "guidance_user")
            let userID = try user.requireID()

            // Enrolled as a student (no authoring authority) — excluded even
            // though the course carries text.
            let studentCourse = try await makeTestCourse(on: app, code: "STUD100")
            studentCourse.mcpInstructions = "Never shown."
            try await studentCourse.save(on: app.db)
            try await makeTestEnrollment(
                on: app, userID: userID, courseID: try studentCourse.requireID(), role: .student)

            // Archived instructor course — excluded (writes are blocked there).
            let archived = try await makeTestCourse(on: app, code: "OLD200", archived: true)
            archived.mcpInstructions = "Stale guidance."
            try await archived.save(on: app.db)
            try await makeTestEnrollment(on: app, userID: userID, courseID: try archived.requireID(), role: .instructor)

            let guidance = try await mcpCourseGuidance(forSubject: "guidance_user", db: app.db)
            #expect(guidance.isEmpty)
        }
    }

    @Test func adminQualifiesThroughAnyEnrollment() async throws {
        try await withTestApp { app in
            // Admins bypass the per-course role floor on writes
            // (evaluateCourseWrite), so a student-role enrollment still counts
            // for them — but enrollment is still required.
            let admin = try await makeTestUser(on: app, username: "guidance_admin", role: "admin")
            let adminID = try admin.requireID()

            let enrolledCourse = try await makeTestCourse(on: app, code: "ADM101")
            enrolledCourse.mcpInstructions = "Admin-visible guidance."
            try await enrolledCourse.save(on: app.db)
            try await makeTestEnrollment(
                on: app, userID: adminID, courseID: try enrolledCourse.requireID(), role: .student)

            // Not enrolled → not included, admin or not (agent scope ⊆ human scope).
            let unenrolled = try await makeTestCourse(on: app, code: "FAR900")
            unenrolled.mcpInstructions = "Out of reach."
            try await unenrolled.save(on: app.db)

            let guidance = try await mcpCourseGuidance(forSubject: "guidance_admin", db: app.db)
            #expect(
                guidance == [
                    MCPCourseGuidance(
                        courseCode: "ADM101", text: "Admin-visible guidance.", isCustomized: true)
                ])
        }
    }

    @Test func unknownSubjectResolvesToNoGuidance() async throws {
        try await withTestApp { app in
            let guidance = try await mcpCourseGuidance(forSubject: "nobody_here", db: app.db)
            #expect(guidance.isEmpty)
        }
    }

    @Test func unknownSubjectResolvesToNoGuidanceWhenOtherAccountsHaveSome() async throws {
        try await withTestApp { app in
            let other = try await makeTestUser(on: app, username: "guidance_other")
            let course = try await makeTestCourse(on: app, code: "OTH101")
            course.mcpInstructions = "Only for the other account."
            try await course.save(on: app.db)
            try await makeTestEnrollment(
                on: app, userID: try other.requireID(), courseID: try course.requireID(), role: .instructor)

            let guidance = try await mcpCourseGuidance(forSubject: "nobody_here", db: app.db)
            #expect(guidance.isEmpty)
        }
    }

    // MARK: - initialize integration

    private func initializeInstructions(
        _ app: Application, subject: String
    ) async throws -> String {
        let dispatcher = MCPDispatcher(
            serverInfo: MCPServerInfo(name: "Chickadee MCP", version: "test"))
        let request = JSONRPCRequest(jsonrpc: "2.0", id: .number(1), method: "initialize", params: nil)
        let response = try #require(
            await dispatcher.dispatch(request, context: mcpContext(app, subject: subject)))
        guard case .object(let result)? = response.result,
            case .string(let instructions)? = result["instructions"]
        else {
            Issue.record("initialize result carried no instructions string")
            return ""
        }
        return instructions
    }

    @Test func initializeCarriesPerCourseGuidanceForTheSubject() async throws {
        try await withTestApp { app in
            let user = try await makeTestUser(on: app, username: "guidance_user")
            let course = try await makeTestCourse(on: app, code: "CS136")
            course.mcpInstructions = "Refer to the textbook as CP4."
            try await course.save(on: app.db)
            try await makeTestEnrollment(
                on: app, userID: try user.requireID(), courseID: try course.requireID(), role: .instructor)

            let instructions = try await initializeInstructions(app, subject: "guidance_user")
            #expect(instructions.hasPrefix(MCPServerInstructions.text))
            #expect(instructions.contains("Course-specific authoring voice"))
            #expect(instructions.contains("Course CS136:\nRefer to the textbook as CP4."))
        }
    }

    @Test func initializeWithoutGuidanceServesTheHouseTextExactly() async throws {
        try await withTestApp { app in
            _ = try await makeTestUser(on: app, username: "guidance_user")
            let instructions = try await initializeInstructions(app, subject: "guidance_user")
            #expect(instructions == MCPServerInstructions.text)
        }
    }

    @Test func initializeIsUnchangedForACourseStillOnTheDefault() async throws {
        // An authorable course that has not customized its voice must not add
        // a redundant copy of the default to the handshake.
        try await withTestApp { app in
            let user = try await makeTestUser(on: app, username: "guidance_user")
            let course = try await makeTestCourse(on: app, code: "CS136")
            try await makeTestEnrollment(
                on: app, userID: try user.requireID(), courseID: try course.requireID(), role: .instructor)

            let instructions = try await initializeInstructions(app, subject: "guidance_user")
            #expect(instructions == MCPServerInstructions.text)
        }
    }

    @Test func initializeOnADatabaselessAppServesTheHouseText() async throws {
        // The transport can be mounted on an app with no database at all
        // (MCPEndpointTests' fixture). request.db is a Fluent fatalError there,
        // so the guidance layer must skip the lookup entirely — regression
        // guard for the ToolContext.hasDatabase check.
        let app = try await Application.make(.testing)
        try await withApp(app) { app in
            let instructions = try await initializeInstructions(app, subject: "tester")
            #expect(instructions == MCPServerInstructions.text)
        }
    }
}
