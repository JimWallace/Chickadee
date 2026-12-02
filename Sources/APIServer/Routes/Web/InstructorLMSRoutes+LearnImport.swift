// APIServer/Routes/Web/InstructorLMSRoutes+LearnImport.swift
//
// POST /instructor/brightspace/import-students — enrols the students on the
// active course's LEARN classlist. It reads the classlist with the course's
// resolved BrightSpace client, keeps the members whose role is Student
// (`LearnClasslistImport`), and sends their usernames through
// `enrollUsernamesInCourse`, the path the username and CSV enrolment use. An
// existing account is enrolled at once; any other username becomes a
// pre-enrolment, resolved at first sign-in.
//
// The action only adds. It never removes, unenrols or changes the role of an
// existing enrolment, so a TA or instructor who is also on the classlist stays
// as they are. A classlist that is empty, or that holds no student, imports
// nothing and says so: an empty read is far more likely a LEARN fault (or a
// key without classlist permission) than an empty class.

import Core
import Fluent
import Foundation
import Vapor

extension InstructorLMSRoutes {

    // MARK: - POST /instructor/brightspace/import-students

    @Sendable
    func brightspaceImportStudents(req: Request) async throws -> Response {
        let user = try req.auth.require(APIUser.self)
        guard let course = try await req.activeCourseForWrite(user, atLeast: CourseRoleFloor.brightSpaceBinding),
            let courseUUID = course.id
        else {
            return brightspaceRedirect(req, error: "No active course.")
        }
        guard let orgUnitID = course.brightspaceOrgUnitID, !orgUnitID.isEmpty else {
            return brightspaceRedirect(req, error: "Link this course to its LEARN org unit first.")
        }
        guard let client = try await req.application.brightSpaceClient(forCourse: course) else {
            return brightspaceRedirect(req, error: "BrightSpace isn't connected for this course yet.")
        }

        let classlist: [BrightSpaceClasslistEntry]
        do {
            classlist = try await client.fetchClasslist(orgUnitID: orgUnitID, on: req.application)
        } catch {
            req.logger.warning("LEARN student import: classlist fetch failed: \(error)")
            return brightspaceRedirect(req, error: learnFailureText(error, action: "read the LEARN classlist"))
        }
        guard !classlist.isEmpty else {
            return brightspaceRedirect(
                req,
                error: "LEARN returned an empty classlist for this course, so no student was imported.")
        }

        let selection = LearnClasslistImport(classlist: classlist)
        guard !selection.studentUsernames.isEmpty else {
            return brightspaceRedirect(
                req,
                error: "The LEARN classlist lists \(classlist.count) "
                    + "\(classlist.count == 1 ? "person" : "people"), but none with the Student role "
                    + "and a username, so no student was imported.")
        }

        let result = try await enrollUsernamesInCourse(
            selection.studentUsernames, courseID: courseUUID, on: req.db)
        let summary = LearnImportSummary(selection: selection, result: result)

        await AuditLogger.record(
            action: .enrollmentBulkAdded,
            targetType: .course,
            targetID: courseUUID.uuidString,
            metadata: [
                "course_code": course.code,
                "source": "learn_classlist",
                "org_unit": orgUnitID,
                "enrolled": String(result.enrolledCount),
                "pre_enrolled": String(result.preEnrolledCount),
                "already_enrolled": String(result.alreadyEnrolledCount),
                "skipped_no_username": String(summary.skippedNoUsername),
                "not_student_role": String(selection.notStudentRole),
            ],
            courseID: courseUUID,
            on: req
        )
        return brightspaceRedirect(req, success: summary.flash)
    }
}

/// The counts the import reports, and the one-line flash built from them.
struct LearnImportSummary: Equatable, Sendable {
    /// Students enrolled now plus students pre-enrolled for their first sign-in.
    let added: Int
    let addedAtFirstSignIn: Int
    let alreadyEnrolled: Int
    /// No username on LEARN, a LEARN test account, or a username that
    /// `enrollUsernamesInCourse` refused to record.
    let skippedNoUsername: Int
    let notStudentRole: Int

    init(selection: LearnClasslistImport, result: EnrollUsernamesResult) {
        self.added = result.enrolledCount + result.preEnrolledCount
        self.addedAtFirstSignIn = result.preEnrolledCount
        self.alreadyEnrolled = result.alreadyEnrolledCount
        self.skippedNoUsername = selection.skippedNoUsername + result.rejectedUsernames.count
        self.notStudentRole = selection.notStudentRole
    }

    var flash: String {
        var added = "\(self.added) added"
        if addedAtFirstSignIn > 0 {
            added += " (\(addedAtFirstSignIn) at first sign-in)"
        }
        return "Imported students from LEARN: \(added), \(alreadyEnrolled) already enrolled, "
            + "\(skippedNoUsername) skipped (no username), \(notStudentRole) not student role."
    }
}
