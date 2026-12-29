// APIServer/Routes/Web/InstructorDashboardRoutes+LabTimes.swift
//
// The Groups tab's "Fetch lab times" (docs/lab-groups.md, "Lab times"): reads
// each lab's meeting days and times from UW's public Schedule of Classes now.
//
//   POST /instructor/groups/lab-times → read the active course's lab times
//
// Course staff (TA and up) may read them, in a course that is not archived:
// it changes no group and no membership, only the times shown beside them. A
// failure keeps the stored times and shows why.

import Core
import Fluent
import Foundation
import Vapor

extension InstructorDashboardRoutes {

    @Sendable
    func fetchLabTimes(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        let course = try await req.requireActiveCourseForWrite(user, atLeast: .ta, action: "fetching lab times")
        let courseID = try course.requireID()
        guard let set = try await CourseGroupStore.sets(courseID: courseID, on: req.db).first else {
            return try await renderGroupsPage(
                req: req, flash: FlashMessages(error: "This course has no groups to fetch lab times for."))
        }
        let outcome: LabScheduleService.Outcome
        do {
            outcome = try await LabScheduleService.refresh(
                set: set, course: course, fetch: req.application.uwSchedulePageFetch, logger: req.logger,
                on: req.db)
        } catch let error as UWScheduleError {
            return try await renderGroupsPage(req: req, flash: FlashMessages(error: error.summary))
        }
        await Self.auditGroups(
            change: "lab_times_fetched", title: set.name, courseID: courseID,
            extra: ["matched": String(outcome.matched)], on: req)
        if outcome.matched == 0 && outcome.groups > 0 {
            return try await renderGroupsPage(
                req: req,
                flash: FlashMessages(
                    notice: "No group is named as a section of \(outcome.courseText) is, such as Lab 101."))
        }
        return req.redirect(to: "/instructor/groups?notice=\(GroupsNotice.labTimesFetched.rawValue)")
    }
}
