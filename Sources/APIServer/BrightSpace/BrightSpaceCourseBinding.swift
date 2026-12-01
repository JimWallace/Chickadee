// APIServer/BrightSpace/BrightSpaceCourseBinding.swift
//
// Binding a course to its LEARN org unit, and mapping its assignments to
// the org unit's grade items by name. Functions over models, a database and
// the application, never a `Request`: the handlers in
// `InstructorLMSRoutes+BrightSpace.swift` decode the form, flash the
// outcome, write the audit entry and redirect. Moved out of the route
// extension in #1654 (slice 3).

import Fluent
import Foundation
import Vapor

enum BrightSpaceCourseBinding {

    /// What D2L said about the org unit after the binding was saved. The
    /// binding is saved before verification in every case: a key that cannot
    /// see the org unit is reported here, where the instructor is still
    /// holding the form, rather than at grade-push time.
    enum Verification: Equatable {
        /// D2L reported the org unit, and its name is stored on the course.
        case verified(name: String)
        /// No client resolved for the course, so nothing was checked.
        case unverified
        /// D2L reports no such org unit, or the key cannot see it.
        case notFound
        /// The lookup failed; the text is the transport's description.
        case failed(String)
    }

    /// Why an org unit could not be bound.
    enum BindError: Error, Equatable {
        /// The binder has no stored key and the deployment has no service
        /// account, so no key could verify the org unit or push to it.
        case binderNotConnected
        /// The binder has no stored key, and the course's key (the service
        /// account, unless an instructor is designated) did not confirm the
        /// org unit. Nothing was saved. The associated value says why.
        case notVerified(Verification)
    }

    /// Clears the course's org-unit binding. The sync identity is left alone.
    static func clearOrgUnit(course: APICourse, on db: any Database) async throws {
        course.brightspaceOrgUnitID = nil
        course.brightspaceOrgUnitName = nil
        try await course.save(on: db)
    }

    /// Binds `orgUnitID` to the course and verifies the org unit with the
    /// course's resolved key.
    ///
    /// A binder with a stored key becomes the course's grade-sync identity
    /// (the "binder = default" rule), and the binding is saved before
    /// verification, whatever D2L says.
    ///
    /// A binder with none may bind only when the deployment has a service
    /// account, as the LEARN tab offers the control in that case
    /// (`BrightSpacePagePresenter.learnPageFacts`). The sync identity is left
    /// as it is, and the binding is saved only when the course's key confirms
    /// the org unit: otherwise any instructor could point a course at another
    /// LEARN course that the service account can write to. A refusal throws
    /// `BindError.notVerified` and leaves the course unchanged.
    static func bindOrgUnit(
        course: APICourse,
        orgUnitID: String,
        binderUUID: UUID,
        on db: any Database,
        application: Application
    ) async throws -> Verification {
        let binderConnected = try await BrightSpaceCredentialStore.load(userID: binderUUID, on: db) != nil
        if !binderConnected {
            guard application.brightSpaceUsesServiceAccount else { throw BindError.binderNotConnected }
            let verification = try await verify(orgUnitID: orgUnitID, course: course, application: application)
            guard case .verified(let name) = verification else { throw BindError.notVerified(verification) }
            course.brightspaceOrgUnitID = orgUnitID
            course.brightspaceOrgUnitName = name
            try await course.save(on: db)
            return verification
        }

        course.brightspaceOrgUnitID = orgUnitID
        course.brightspaceSyncUserID = binderUUID
        course.brightspaceOrgUnitName = nil
        try await course.save(on: db)

        let verification = try await verify(orgUnitID: orgUnitID, course: course, application: application)
        if case .verified(let name) = verification {
            course.brightspaceOrgUnitName = name
            try await course.save(on: db)
        }
        return verification
    }

    /// Looks the org unit up with the course's resolved key. Writes nothing.
    private static func verify(
        orgUnitID: String, course: APICourse, application: Application
    ) async throws -> Verification {
        guard let client = try await application.brightSpaceClient(forCourse: course) else {
            return .unverified
        }
        do {
            guard let info = try await client.getOrgUnit(orgUnitID: orgUnitID, on: application) else {
                return .notFound
            }
            return .verified(name: info.name)
        } catch {
            application.logger.warning("BrightSpace org-unit verification failed for \(orgUnitID): \(error)")
            return .failed(error.localizedDescription)
        }
    }

    /// Maps unmapped assignments to D2L grade items whose name matches the
    /// assignment title (trimmed, case-insensitive). Only fills empty
    /// mappings — never overrides an existing one — so it is safe to re-run.
    /// Returns how many assignments were mapped. Throws when the grade book
    /// cannot be read.
    static func autoMap(
        courseUUID: UUID,
        orgUnitID: String,
        client: BrightSpaceAPIClient,
        on db: any Database,
        application: Application
    ) async throws -> Int {
        let gradeObjects = try await client.listGradeObjects(orgUnitID: orgUnitID, on: application)

        // Index grade items by normalized name; first wins if D2L has duplicates.
        var idByName: [String: String] = [:]
        for object in gradeObjects {
            let key = object.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty, idByName[key] == nil { idByName[key] = object.id }
        }

        let assignments = try await APIAssignment.query(on: db)
            .filter(\.$courseID == courseUUID)
            .all()
        var mapped = 0
        for assignment in assignments where (assignment.brightspaceGradeObjectID ?? "").isEmpty {
            let key = assignment.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let objectID = idByName[key] {
                assignment.brightspaceGradeObjectID = objectID
                try await assignment.save(on: db)
                mapped += 1
            }
        }
        return mapped
    }
}
