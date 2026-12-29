// Tests/APITests/Pages/InstructorMCPPanelTests.swift
//
// The instructor MCP tab (the course's authoring voice for connected agents):
// staff-only visibility, the default seeded into the editor, TA read-only
// rendering, the instructor save / reset round-trip (with the length guard and
// the unedited-default shortcut), and the TA save refusal.

import Core
import Fluent
import Foundation
import Testing
import VaporTesting

@testable import APIServer

@Suite struct InstructorMCPPanelTests {

    /// Logs in a per-course TA in the shared TEST101 course: a plain user whose
    /// only staff standing is the `.ta` enrollment (upserted, since the `.auto`
    /// course auto-enrolls them as `.student` at login).
    private func activeCourse(on app: Application) async throws -> APICourse {
        let courseID = try await app.testCourseID(enrollmentMode: .auto)
        return try #require(try await APICourse.find(courseID, on: app.db))
    }

    // MARK: - Access + rendering

    @Test func studentCannotAccessMCPTab() async throws {
        try await withTestApp { app in
            let cookie = try await arLoginAsStudent(on: app)
            try await app.asyncTest(
                .GET, "/instructor/mcp",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in #expect(res.status == .forbidden) })
        }
    }

    @Test func instructorSeesEditorSeededWithTheDefault() async throws {
        try await withTestApp { app in
            let cookie = try await arLoginAsInstructor(on: app)
            try await app.asyncTest(
                .GET, "/instructor/mcp",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let html = res.body.string
                    #expect(html.contains("Authoring voice"))
                    #expect(html.contains(">Save<"))
                    // An uncustomized course starts on the Chickadee default,
                    // seeded into the one editable box.
                    #expect(html.contains("Authoring voice for Chickadee assignments"))
                    #expect(html.contains("<dd>Chickadee default</dd>"))
                    // Nothing to reset while the course is still inheriting.
                    #expect(!html.contains("Reset to Chickadee default"))
                })
        }
    }

    @Test func taSeesReadOnlyPanel() async throws {
        try await withTestApp { app in
            let cookie = try await loginAsCourseTA("testta", on: app)
            try await app.asyncTest(
                .GET, "/instructor/mcp",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let html = res.body.string
                    // The page may escape the apostrophe in "course's", so match an
                    // apostrophe-free slice of the read-only note.
                    #expect(html.contains("instructors can edit its authoring voice"))
                    // No save/reset controls at all for a TA; the box renders
                    // with the disabled attribute.
                    #expect(!html.contains(">Save<"))
                    #expect(!html.contains("Reset to Chickadee default"))
                    #expect(html.contains(" disabled>"))
                })
        }
    }

    /// Each redirect target that the save and attestation routes use shows
    /// its own sentence on the panel.
    @Test(arguments: [
        ("saved=1", "Saved. Connected agents pick it up the next time they connect."),
        ("saved=reset", "Reset to the Chickadee default."),
        ("saved=attested", "Recorded."),
        ("saved=withdrawn", "Withdrawn."),
        ("error=length", "The guide is limited to \(InstructorDashboardRoutes.mcpGuidanceMaxLength) characters."),
        ("error=course", "No active course."),
        ("error=enrollment", "Only course staff enrolled in this course can record this."),
    ])
    func eachRedirectShowsItsSentence(query: String, sentence: String) async throws {
        try await withTestApp { app in
            let cookie = try await arLoginAsInstructor(on: app)
            try await app.asyncTest(
                .GET, "/instructor/mcp?\(query)",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    #expect(res.body.string.contains(sentence), "?\(query)")
                })
        }
    }

    /// A value that names no notice shows none of the sentences.
    @Test func anUnknownRedirectValueShowsNoSentence() async throws {
        try await withTestApp { app in
            let cookie = try await arLoginAsInstructor(on: app)
            try await app.asyncTest(
                .GET, "/instructor/mcp?saved=other&error=other",
                beforeRequest: { req in req.headers.add(name: .cookie, value: cookie) },
                afterResponse: { res in
                    #expect(res.status == .ok)
                    let html = res.body.string
                    #expect(!html.contains("Connected agents pick it up"))
                    #expect(!html.contains("Reset to the Chickadee default."))
                    #expect(!html.contains("Recorded."))
                    #expect(!html.contains("Withdrawn."))
                    #expect(!html.contains("No active course."))
                    #expect(!html.contains("The guide is limited to"))
                    #expect(!html.contains("Only course staff enrolled in this course can record this."))
                })
        }
    }

    // MARK: - Save round-trip

    @Test func instructorCustomizesThenResetsTheVoice() async throws {
        try await withTestApp { app in
            let cookie = try await arLoginAsInstructor(on: app)
            let (csrf, sessionCookie) = try await csrfFields(
                for: "/instructor/mcp", cookie: cookie, on: app)
            // An edited copy of the default: the realistic shape of the edit,
            // and it exercises the CRLF normalization browsers submit with.
            let edited = MCPServerInstructions.authoringVoice + "\n\nUse metric units throughout."
            let asBrowserSubmits = edited.replacingOccurrences(of: "\n", with: "\r\n")

            try await app.asyncTest(
                .POST, "/instructor/mcp",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    try req.content.encode(
                        ["instructions": asBrowserSubmits, "_csrf": csrf], as: .urlEncodedForm)
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                    #expect(res.headers.first(name: .location) == "/instructor/mcp?saved=1")
                })
            var course = try await activeCourse(on: app)
            // Stored with \n line endings, and now the course's own voice.
            #expect(course.mcpInstructions == edited)
            #expect(courseHasCustomAuthoringVoice(course))

            // The saved text renders back into the box, now offering a reset.
            try await app.asyncTest(
                .GET, "/instructor/mcp",
                beforeRequest: { req in req.headers.add(name: .cookie, value: sessionCookie) },
                afterResponse: { res in
                    let html = res.body.string
                    #expect(html.contains("Use metric units throughout."))
                    #expect(html.contains("<dd>Customized</dd>"))
                    #expect(html.contains("Reset to Chickadee default"))
                })

            // Reset drops back to inheriting the default.
            try await app.asyncTest(
                .POST, "/instructor/mcp",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    try req.content.encode(
                        ["instructions": asBrowserSubmits, "action": "reset", "_csrf": csrf],
                        as: .urlEncodedForm)
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                    #expect(res.headers.first(name: .location) == "/instructor/mcp?saved=reset")
                })
            course = try await activeCourse(on: app)
            #expect(course.mcpInstructions == nil)
            #expect(courseAuthoringVoice(course) == MCPServerInstructions.authoringVoice)
        }
    }

    @Test func savingTheUneditedDefaultKeepsTheCourseInheriting() async throws {
        // Opening the panel and pressing Save without editing must not freeze a
        // verbatim copy of the default onto the course — it stays on the
        // default so later changes to the house guide still flow through.
        try await withTestApp { app in
            let cookie = try await arLoginAsInstructor(on: app)
            let (csrf, sessionCookie) = try await csrfFields(
                for: "/instructor/mcp", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/mcp",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    try req.content.encode(
                        [
                            "instructions": MCPServerInstructions.authoringVoice
                                .replacingOccurrences(of: "\n", with: "\r\n"),
                            "_csrf": csrf,
                        ], as: .urlEncodedForm)
                },
                afterResponse: { res in
                    #expect(res.headers.first(name: .location) == "/instructor/mcp?saved=reset")
                })
            let course = try await activeCourse(on: app)
            #expect(course.mcpInstructions == nil)
        }
    }

    @Test func emptyingTheBoxRestoresTheDefault() async throws {
        try await withTestApp { app in
            let cookie = try await arLoginAsInstructor(on: app)
            let course = try await activeCourse(on: app)
            course.mcpInstructions = "Terse and technical."
            try await course.save(on: app.db)
            let (csrf, sessionCookie) = try await csrfFields(
                for: "/instructor/mcp", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/mcp",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    try req.content.encode(["instructions": "   ", "_csrf": csrf], as: .urlEncodedForm)
                },
                afterResponse: { res in
                    #expect(res.headers.first(name: .location) == "/instructor/mcp?saved=reset")
                })
            let reloaded = try await activeCourse(on: app)
            #expect(reloaded.mcpInstructions == nil)
        }
    }

    @Test func oversizedGuidanceIsRejected() async throws {
        try await withTestApp { app in
            let cookie = try await arLoginAsInstructor(on: app)
            let (csrf, sessionCookie) = try await csrfFields(
                for: "/instructor/mcp", cookie: cookie, on: app)
            let oversized = String(
                repeating: "a", count: InstructorDashboardRoutes.mcpGuidanceMaxLength + 1)

            try await app.asyncTest(
                .POST, "/instructor/mcp",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    try req.content.encode(
                        ["instructions": oversized, "_csrf": csrf], as: .urlEncodedForm)
                },
                afterResponse: { res in
                    #expect(res.status == .seeOther)
                    #expect(res.headers.first(name: .location) == "/instructor/mcp?error=length")
                })
            let course = try await activeCourse(on: app)
            #expect(course.mcpInstructions == nil)
        }
    }

    @Test func taCannotSaveGuidance() async throws {
        try await withTestApp { app in
            let cookie = try await loginAsCourseTA("testta", on: app)
            let (csrf, sessionCookie) = try await csrfFields(
                for: "/instructor/mcp", cookie: cookie, on: app)

            try await app.asyncTest(
                .POST, "/instructor/mcp",
                beforeRequest: { req in
                    req.headers.add(name: .cookie, value: sessionCookie)
                    try req.content.encode(
                        ["instructions": "TA tone takeover", "_csrf": csrf], as: .urlEncodedForm)
                },
                afterResponse: { res in #expect(res.status == .forbidden) })
            let course = try await activeCourse(on: app)
            #expect(course.mcpInstructions == nil)
        }
    }
}
