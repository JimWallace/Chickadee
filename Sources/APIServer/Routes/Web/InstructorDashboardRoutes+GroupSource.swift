// APIServer/Routes/Web/InstructorDashboardRoutes+GroupSource.swift
//
// Where the Groups tab's groups come from (docs/lab-groups.md, "The source
// picker"): an instructor reads them from the LEARN Sections of the course or
// from one of its LEARN group categories, syncs them now, or stops the sync
// and edits them here.
//
//   GET  /instructor/groups/learn-source → the picker: Sections and categories
//   POST /instructor/groups/source  → `source` = learnSections,
//                                     learnGroups:<categoryID> or manual
//   POST /instructor/groups/sync    → read the groups from LEARN now
//
// Both writes change the active course's group set, at the instructor floor, in a
// course that is not archived, as the other Groups writes do.

import Core
import Fluent
import Foundation
import Vapor

extension InstructorDashboardRoutes {

    private struct SourceForm: Content {
        var source: String?
    }

    /// True when the course can read its groups from LEARN: the deployment
    /// has BrightSpace credentials and the course is linked to an org unit.
    static func learnLinked(_ course: APICourse, on application: Application) -> Bool {
        application.brightSpaceAppCredentials != nil && !(course.brightspaceOrgUnitID ?? "").isEmpty
    }

    /// GET /instructor/groups/learn-source: the Groups tab with the LEARN
    /// source picker open. Reads the course's group categories from LEARN
    /// now, so the tab itself never waits on LEARN. Changes nothing.
    @Sendable
    func learnSourcePage(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let course = try await requireWritableCourse(user: user, on: req)
        let categories: [BrightSpaceGroupCategory]
        switch try await learnCategories(for: course, req: req) {
        case .success(let read): categories = read
        case .failure(let problem):
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: problem.message))
        }
        let set = try await CourseGroupStore.sets(courseID: try course.requireID(), on: req.db).first
        let selected: String =
            switch set?.source {
            case .learnGroups:
                set?.externalID.map(LearnSourceChoices.value(forCategoryID:)) ?? LearnSourceChoices.sectionsValue
            default: LearnSourceChoices.sectionsValue
            }
        var hasGroups = false
        if let setID = set?.id {
            hasGroups = try await !CourseGroupStore.groups(inSet: setID, on: req.db).isEmpty
        }
        let choices = LearnSourceChoices(
            categories: categories.map { LearnSourceChoices.Category(id: $0.categoryID, name: $0.name) },
            selectedValue: selected, replacesGroups: hasGroups)
        return try await renderGroupsPage(req: req, flash: FlashMessages(), learnChoices: choices)
    }

    @Sendable
    func setGroupSource(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let course = try await requireWritableCourse(user: user, on: req)
        let courseID = try course.requireID()
        let source = try await req.decodeContent(SourceForm.self).source ?? ""
        if source == CourseGroupSource.learnSections.rawValue {
            return try await switchToLearn(.learnSections, categoryID: nil, course: course, req: req)
        }
        if let categoryID = LearnSourceChoices.categoryID(in: source) {
            return try await switchToLearn(.learnGroups, categoryID: categoryID, course: course, req: req)
        }
        guard source == CourseGroupSource.manual.rawValue else {
            throw AppError.invalidParameter(name: "source", reason: "Unknown group source.")
        }
        let previous = try await CourseGroupStore.sets(courseID: courseID, on: req.db).first?.sourceRaw
        let set = try await CourseGroupStore.setSource(.manual, courseID: courseID, on: req.db)
        if previous != CourseGroupSource.manual.rawValue {
            try await CourseGroupStore.endJoinPlacements(in: set, on: req.db)
        }
        await Self.auditGroups(change: "source_manual", title: set.name, courseID: courseID, on: req)
        return req.redirect(to: "/instructor/groups?notice=\(GroupsNotice.learnStopped.rawValue)")
    }

    /// Makes the LEARN Sections, or the group category `categoryID`, the
    /// source of the course's groups, and reads them at once. A category is
    /// checked against LEARN's list first. The set keeps its name. A failed
    /// first read puts the set back as it was, so the groups stay editable
    /// and the error is true.
    private func switchToLearn(
        _ source: CourseGroupSource, categoryID: String?, course: APICourse, req: Request
    ) async throws -> Response {
        let courseID = try course.requireID()
        guard Self.learnLinked(course, on: req.application) else {
            return try await renderGroupsPage(
                req: req, flash: FlashMessages(error: "Link this course to LEARN on the LEARN tab first."))
        }
        if let categoryID {
            switch try await learnCategories(for: course, req: req) {
            case .failure(let problem):
                return try await renderGroupsPage(req: req, flash: FlashMessages(error: problem.message))
            case .success(let categories):
                guard categories.contains(where: { $0.categoryID == categoryID }) else {
                    return try await renderGroupsPage(
                        req: req, flash: FlashMessages(error: "LEARN no longer lists that group category."))
                }
            }
        }
        let previous = try await CourseGroupStore.sets(courseID: courseID, on: req.db).first
        let restore = previous.map { (source: $0.sourceRaw, externalID: $0.externalID) }
        let set = try await CourseGroupStore.setSource(source, externalID: categoryID, courseID: courseID, on: req.db)
        if let problem = try await syncFromLearn(set, course: course, req: req) {
            if let restore {
                set.sourceRaw = restore.source
                set.externalID = restore.externalID
                try await set.save(on: req.db)
            } else {
                try await set.delete(on: req.db)
            }
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: problem))
        }
        if restore?.source != source.rawValue || restore?.externalID != categoryID {
            try await CourseGroupStore.endJoinPlacements(in: set, on: req.db)
        }
        let change = source == .learnGroups ? "source_learn_groups" : "source_learn_sections"
        await Self.auditGroups(
            change: change, title: set.name, courseID: courseID,
            extra: categoryID.map { ["category_id": $0] } ?? [:], on: req)
        return req.redirect(to: "/instructor/groups?notice=\(GroupsNotice.learnSynced.rawValue)")
    }

    /// Why the course's group categories could not be read.
    private enum LearnReadProblem: Error {
        case notLinked
        case readFailed

        /// The error banner's sentence.
        var message: String {
            switch self {
            case .notLinked: "Link this course to LEARN on the LEARN tab first."
            case .readFailed: "The group categories could not be read from LEARN. Try again later."
            }
        }
    }

    /// The course's LEARN group categories, or why they could not be read.
    private func learnCategories(
        for course: APICourse, req: Request
    ) async throws -> Result<[BrightSpaceGroupCategory], LearnReadProblem> {
        guard Self.learnLinked(course, on: req.application), let orgUnitID = course.brightspaceOrgUnitID,
            let client = try await req.application.brightSpaceClient(forCourse: course)
        else {
            return .failure(.notLinked)
        }
        do {
            return .success(try await client.fetchGroupCategories(orgUnitID: orgUnitID, on: req.application))
        } catch {
            req.logger.warning("LEARN group categories could not be read from the Groups tab: \(error)")
            return .failure(.readFailed)
        }
    }

    @Sendable
    func syncGroupsFromLearn(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let course = try await requireWritableCourse(user: user, on: req)
        guard let set = try await CourseGroupStore.sets(courseID: try course.requireID(), on: req.db).first,
            set.source == .learnSections || set.source == .learnGroups
        else {
            return try await renderGroupsPage(
                req: req,
                flash: FlashMessages(error: "These groups are not read from LEARN, so there is nothing to sync."))
        }
        if let problem = try await syncFromLearn(set, course: course, req: req) {
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: problem))
        }
        return req.redirect(to: "/instructor/groups?notice=\(GroupsNotice.learnSynced.rawValue)")
    }

    /// The active course, when the user may change its groups.
    private func requireWritableCourse(user: APIUser, on req: Request) async throws -> APICourse {
        try await req.requireActiveCourseForWrite(user, atLeast: .instructor, action: "managing groups")
    }

    /// Reads the set from LEARN now, as the ten-minute sweep does. Returns
    /// nil when it did, else the reason it did not, for the error banner. A
    /// sync that fails changes nothing: its writes are one transaction.
    private func syncFromLearn(_ set: APICourseGroupSet, course: APICourse, req: Request) async throws -> String? {
        guard let orgUnitID = course.brightspaceOrgUnitID, !orgUnitID.isEmpty,
            let client = try await req.application.brightSpaceClient(forCourse: course)
        else {
            return "LEARN is not connected for this course, so its groups cannot be read. See the LEARN tab."
        }
        let result: CourseGroupStore.SyncResult?
        do {
            result = try await syncLearnGroupSet(
                set, orgUnitID: orgUnitID, client: client, on: req.db, application: req.application)
        } catch {
            req.logger.warning("LEARN group sync from the Groups tab failed: \(error)")
            return "The groups could not be read from LEARN. Try again later."
        }
        guard let result else {
            return "LEARN listed no groups or no students for this course, so nothing changed."
        }
        await Self.auditGroups(
            change: "learn_synced", title: set.name, courseID: set.courseID,
            extra: ["placed": String(result.placed)], on: req)
        return nil
    }
}
