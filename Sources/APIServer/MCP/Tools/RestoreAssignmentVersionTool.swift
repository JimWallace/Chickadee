// APIServer/MCP/Tools/RestoreAssignmentVersionTool.swift
//
// Write tool: put an assignment's content back to a recorded version
// (docs/assignment-versioning.md). The recovery half of the feature — the
// reason the snapshots exist.
//
// History stays LINEAR and APPEND-ONLY. A restore does not rewind the counter
// or delete anything: it writes the restored content as a NEW version stamped
// `restore:<n>`, so the restore is itself recorded, itself undoable, and the
// timeline still reads as what happened in the order it happened.
//
// Content only. The manifest, the setup-zip files, and the starter notebook go
// back; the title, due date, visibility, course section, and BrightSpace
// mapping do not. A recovery action must never silently reopen an assignment or
// move a deadline students have already seen, so the response reports the
// snapshot's metadata for the human to reapply deliberately if they want it.
//
// A restore changes what is graded, so it runs the standard content-edit
// chokepoint (`finalizeContentEdit`): the assignment closes if it was open,
// existing submissions are re-queued against the restored suite, and validation
// re-runs. The response reports both, because "I restored version 3" and "I
// just re-graded 240 submissions" are the same action and the agent should say
// so.

import Core
import Fluent
import Foundation
import Vapor

struct RestoreAssignmentVersionTool: ContentTool {
    struct Input: Decodable, Sendable {
        let assignmentPublicID: String
        /// The version to restore, from list_assignment_versions.
        let version: Int
    }

    struct Output: Encodable, Sendable {
        let assignmentPublicID: String
        /// The version that was restored.
        let restoredFromVersion: Int
        /// The new version recorded by this restore.
        let newVersion: Int
        let filesRestored: Int
        let notebookRestored: Bool
        /// True when the restore closed a previously-open assignment.
        let assignmentClosed: Bool
        /// Existing submissions re-queued to re-grade against the restored suite.
        let submissionsRequeued: Int
        /// True when the restored content already matched the live content, so
        /// nothing changed and no new version was written.
        let alreadyCurrent: Bool
        /// The title the assignment had at the restored version, when it differs
        /// from the current one. Metadata is NOT restored; this is reported so a
        /// human can reapply it deliberately.
        let titleAtVersion: String?
    }

    static let name = "restore_assignment_version"
    static let description =
        "Restore an assignment's content to a recorded version: its manifest, test-setup files, and "
        + "starter notebook are put back as they were. Use it to undo a bad edit — read the version "
        + "first with get_assignment_version to confirm it is the one you want. History is "
        + "append-only: the restore is recorded as a NEW version (nothing is deleted, and the "
        + "restore is itself undoable). CONTENT ONLY — the title, due date, and visibility are left "
        + "alone, so a restore can never reopen an assignment or move a deadline. Like any content "
        + "edit it CLOSES a currently-open assignment, RE-GRADES every existing submission against "
        + "the restored suite, and re-runs validation; the response reports how many submissions "
        + "were re-queued. Re-open with update_assignment(visibility:\"open\") once validation "
        + "passes. Requires the instructor role in the assignment's course."
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "assignmentPublicID": MCPSchema.assignmentPublicID,
            "version": .object([
                "type": .string("integer"),
                "description": .string(
                    "Version number to restore, from list_assignment_versions."),
            ]),
        ]),
        "required": .array([.string("assignmentPublicID"), .string("version")]),
        "additionalProperties": .bool(false),
    ])
    static let outputSchema: JSONValue? = .object([
        "type": .string("object"),
        "properties": .object([
            "assignmentPublicID": MCPSchema.string,
            "restoredFromVersion": MCPSchema.integer,
            "newVersion": MCPSchema.integer,
            "filesRestored": MCPSchema.integer,
            "notebookRestored": MCPSchema.boolean,
            "assignmentClosed": MCPSchema.boolean,
            "submissionsRequeued": MCPSchema.integer,
            "alreadyCurrent": MCPSchema.boolean,
            "titleAtVersion": .object(["type": .array([.string("string"), .string("null")])]),
        ]),
        "required": .array([
            .string("assignmentPublicID"), .string("restoredFromVersion"), .string("newVersion"),
            .string("filesRestored"), .string("assignmentClosed"), .string("alreadyCurrent"),
        ]),
    ])
    static let annotations: MCPToolAnnotations? = MCPToolAnnotations(
        readOnlyHint: false, destructiveHint: true, idempotentHint: true)
    static let requiredScopes: Set<ContentScope> = [.write]

    func execute(_ input: Input, _ context: ToolContext) async throws -> Output {
        // Instructor-only: a restore re-grades every submission on the setup,
        // which is an assignment-lifecycle action, not routine content editing.
        // The seam also seeds the pre-restore baseline, so the state being
        // replaced is itself recoverable.
        let (assignment, setup) = try await context.authorizedAssignmentAndSetupForWrite(
            publicID: input.assignmentPublicID, atLeast: .instructor)
        let setupID = setup.id ?? ""

        let target = try await GetAssignmentVersionTool.requireVersion(
            setupID: setupID, number: input.version, on: context.mainDB)

        let directory = context.request.application.testSetupsDirectory
        let blobs = AssignmentVersionBlobStore(testSetupsDirectory: directory)
        let fileMap = target.decodedFileMap()

        // Nothing to do when the target already IS the live content. Reported
        // rather than silently succeeding: an agent that restored the wrong
        // version needs to know its call changed nothing, not infer it.
        //
        // A live zip that `unzip` cannot read is not current, whatever the
        // target holds: the restore is what repairs it, so it goes on to
        // rewrite the zip rather than fail on the damage it would fix.
        let liveHash: String?
        do {
            liveHash = try await AssignmentVersionSnapshotBuilder.build(setup: setup, blobs: blobs)
                .snapshotHash
        } catch is AssignmentVersionSnapshotError {
            liveHash = nil
        }
        guard liveHash != target.snapshotHash else {
            return Output(
                assignmentPublicID: input.assignmentPublicID,
                restoredFromVersion: target.versionNumber,
                newVersion: target.versionNumber,
                filesRestored: fileMap.count,
                notebookRestored: false,
                assignmentClosed: false,
                submissionsRequeued: 0,
                alreadyCurrent: true,
                titleAtVersion: nil)
        }

        // An older version may predate the declared type: browser grading on
        // what is now an Assignment, or no activity on what is now a Class
        // activity. Refused before anything is written, like every other door
        // (docs/assignment-types.md). Only a rule the restore introduces.
        if let restored = decodeManifest(fromJSON: target.manifest),
            let violation = ManifestCoherence.violation(
                for: assignment.declaredAssignmentType, introducedBy: { $0 = restored }, in: setup.manifest)
        {
            throw MCPToolError.invalidArguments(detail: violation)
        }

        try await Self.materialize(
            target: target, fileMap: fileMap, setup: setup, blobs: blobs,
            testSetupsDirectory: directory)
        // A library dataset the snapshot named may have been deleted since;
        // the restored spec must not claim it (docs/datasets-course-library.md).
        setup.manifest = try await CourseDatasetService.reconciledManifestText(
            setup.manifest, courseID: setup.courseID, zipPath: setup.zipPath, on: context.mainDB)
        try await setup.save(on: context.db)
        // A restored activity that does not run per group ends its sessions,
        // as `ActivityAuthoring.setActivity` does. The group tables are
        // outside the MCP role, so this writes on the main pool.
        let restoredPerGroup = setup.decodedManifest()?.activity?.isPerGroup == true
        if !restoredPerGroup {
            try await ActivitySessionStore.closeOpenSessions(testSetupID: setup.requireID(), on: context.mainDB)
        }
        // A tournament run of the other scope would play on where no page
        // shows it (docs/lab-groups.md, slice 3d).
        try await supersedeRunningTournaments(
            testSetupID: setup.requireID(), outsideScopeOfPerGroup: restoredPerGroup, on: context.db)

        // Re-derive everything downstream of the zip: the shared support-file
        // directory the runner and personalization read, and the generated
        // solution.py. Skipping this would leave the previous version's support
        // files on disk beside the restored suite.
        await Self.rederiveZipDerivedContent(setup: setup, testSetupsDirectory: directory)

        let finalized = try await finalizeContentEdit(
            assignment: assignment, setup: setup, context: context, retest: true)

        // Record explicitly so the row carries `restore:<n>` and
        // `restoredFromVersion` rather than the generic `mcp:<tool>` origin the
        // dispatcher's automatic capture would stamp. That capture still runs
        // afterwards and dedupes to a no-op, since the content now matches.
        let actor = try? await context.requireEligibleSubject()
        let outcome = try await AssignmentVersionStore.record(
            setup: setup,
            request: AssignmentVersionRequest(
                origin: AssignmentVersionOrigin.restore(of: target.versionNumber),
                summary: "restored version \(target.versionNumber)",
                restoredFromVersion: target.versionNumber,
                actor: actor),
            testSetupsDirectory: directory,
            on: context.mainDB)

        return Output(
            assignmentPublicID: input.assignmentPublicID,
            restoredFromVersion: target.versionNumber,
            newVersion: outcome.version ?? target.versionNumber,
            filesRestored: fileMap.count,
            notebookRestored: target.notebookHash != nil,
            assignmentClosed: finalized.assignmentClosed,
            submissionsRequeued: finalized.submissionsRequeued,
            alreadyCurrent: false,
            titleAtVersion: nil)
    }

    // MARK: - Materialization

    /// Rebuilds the setup's zip, notebook, and manifest from `target`.
    ///
    /// The zip is rebuilt from an empty directory and the stale archive deleted
    /// first: `zip -r` ADDS to an existing archive, so repacking in place would
    /// leave files the restored version had deleted sitting in the suite —
    /// every other repack site in the codebase removes first for the same
    /// reason.
    private static func materialize(
        target: APIAssignmentVersion,
        fileMap: [String: String],
        setup: APITestSetup,
        blobs: AssignmentVersionBlobStore,
        testSetupsDirectory: String
    ) async throws {
        let fileManager = FileManager.default
        let workDir = fileManager.temporaryDirectory
            .appendingPathComponent("chickadee-version-restore-\(UUID().uuidString)")
        try fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workDir) }

        for (path, hash) in fileMap {
            try blobs.materialize(hash, to: workDir.appendingPathComponent(path))
        }
        try await replaceSetupZip(zipPath: setup.zipPath, withContentsOf: workDir)

        if let notebookHash = target.notebookHash {
            let path =
                setup.notebookPath ?? (testSetupsDirectory + "\(setup.id ?? "unknown").ipynb")
            let url = URL(fileURLWithPath: path)
            try blobs.materialize(notebookHash, to: url)
            // A snapshot taken before starter outputs were cleared on save
            // still holds them; restoring it must not hand them to students.
            let restored = try Data(contentsOf: url)
            let cleared = NotebookOutputs.stripped(restored)
            // The restore's own version row is recorded from the bytes on disk
            // after this, so the cleared notebook is what that row holds.
            if cleared != restored { try cleared.write(to: url, options: .atomic) }
            setup.notebookPath = path
        }
        // A snapshot with no notebook leaves the current one in place rather
        // than deleting it: the notebook predates versioning on older setups,
        // and destroying it to match a snapshot that never captured one would
        // lose content the restore was never asked to touch.

        setup.manifest = target.manifest
    }

    /// Re-runs the derivations that hang off the zip's contents. The language
    /// is not one of them: it is declared, and the restore brought the
    /// declaration back with the manifest.
    private static func rederiveZipDerivedContent(setup: APITestSetup, testSetupsDirectory: String) async {
        let setupID = setup.id ?? ""
        let props = setup.decodedManifest()
        let scripts = Set((props?.testSuites ?? []).map(\.script))
        await extractSupportFilesToSharedDirectory(
            zipPath: setup.zipPath,
            setupID: setupID,
            testSuiteScripts: scripts,
            testSetupsDirectory: testSetupsDirectory)

        if let solution = await extractZipEntry(zipPath: setup.zipPath, entryName: "solution.ipynb") {
            SolutionNotebookExtractor.writeSolutionPy(
                notebookData: solution,
                sharedDirectory: testSetupsDirectory + "shared/\(setupID)/",
                overwrite: true)
        }
    }
}
