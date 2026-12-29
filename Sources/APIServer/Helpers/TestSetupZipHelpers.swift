// APIServer/Helpers/TestSetupZipHelpers.swift
//
// Zip-archive read/mutate helpers for the test setup file: list, extract,
// add, replace, batch-apply, remove, and the publish-time
// `createRunnerSetupZip` step plus the support-file materializer that copies
// non-test/non-notebook entries into the shared directory.  Extracted from
// AssignmentHelpers.swift (issue #442) — no behaviour changes.
//
// This is the zip layer every directory uses, so it lives in Helpers/, not
// Routes/Web/ (#1726). The download response builders that sat beside it
// stayed with the routes, in `FileResponseHelpers.swift`.

import Core
import Foundation
import Vapor

enum ScriptZipError: Error {
    case fileNotFound(String)
    case invalidUTF8
    case zipFailed
    /// An entry of the existing zip could not be read, so rewriting the zip
    /// would lose it.
    case extractFailed(String)
}

/// Packs `sourceDir` into `zipPath` via `/usr/bin/zip -q -r`, spawned
/// under the shared zip subprocess helper (see `Core/ZipSubprocess.swift`)
/// so it can't race the async helpers in `ZipArchiver.swift` or the
/// other sync zip helpers in this file.  Throws `ScriptZipError.zipFailed`
/// on any failure — caller decides whether to translate to a higher-level
/// error.
func repackZipFromDirectory(zipPath: String, sourceDir: URL) async throws {
    // `/usr/bin/zip -r . ` aborts with "Nothing to do!" (exit 12) when the
    // source directory holds no files. An empty test setup is a legitimate
    // state — attaching personalization inputs to a brand-new assignment before
    // any test script exists, or deleting the last script — so emit a valid
    // empty archive rather than failing the whole save with a raw zip error.
    guard directoryContainsFile(sourceDir) else {
        try writeEmptyZip(at: zipPath)
        return
    }
    let result = try await runZipProcess(
        executablePath: "/usr/bin/zip",
        arguments: ["-q", "-r", zipPath, "."],
        workingDirectory: sourceDir
    )
    guard result.terminationStatus == 0 else { throw ScriptZipError.zipFailed }
}

/// True when `dir` contains at least one regular file (searched recursively).
/// `zip` has "nothing to do" — and exits non-zero — when this is false.
private func directoryContainsFile(_ dir: URL) -> Bool {
    guard
        let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey])
    else { return false }
    for case let url as URL in enumerator.allObjects
    where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
        return true
    }
    return false
}

/// Writes a valid, empty zip archive (a bare 22-byte End-Of-Central-Directory
/// record) to `zipPath`. `zip(1)` refuses to create an empty archive, so we
/// emit the canonical empty-zip bytes directly; `unzip` / `listZipEntries` read
/// it back as an archive with zero entries.
private func writeEmptyZip(at zipPath: String) throws {
    let endOfCentralDirectory: [UInt8] = [0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)
    try? FileManager.default.removeItem(atPath: zipPath)
    try Data(endOfCentralDirectory).write(to: URL(fileURLWithPath: zipPath))
}

// MARK: - Zip upload size guard

/// Upper bounds applied to a freshly-uploaded test-setup zip before it is
/// persisted.  Defaults are deliberately generous for legitimate course
/// material while small enough that a single malicious upload can't
/// exhaust the host's disk.  Per-entry plus total cover the two common
/// zip-bomb shapes: many small entries summing into a giant whole, or
/// one entry that expands wildly.
struct ZipUploadLimits {
    let maxTotalUncompressedBytes: Int
    let maxEntryUncompressedBytes: Int

    static let `default` = ZipUploadLimits(
        maxTotalUncompressedBytes: 256 * 1024 * 1024,
        maxEntryUncompressedBytes: 64 * 1024 * 1024
    )
}

enum ZipUploadValidationError: Error, CustomStringConvertible {
    case inspectionFailed
    case totalSizeExceeded(actualBytes: Int, limitBytes: Int)
    case entrySizeExceeded(name: String, actualBytes: Int, limitBytes: Int)

    var description: String {
        switch self {
        case .inspectionFailed:
            return "Could not read uploaded zip (corrupt or unsupported format)"
        case .totalSizeExceeded(let actual, let limit):
            return "Uploaded zip decompresses to \(actual) bytes; total limit is \(limit) bytes"
        case .entrySizeExceeded(let name, let actual, let limit):
            return "Zip entry '\(name)' decompresses to \(actual) bytes; per-entry limit is \(limit) bytes"
        }
    }
}

/// Inspects the supplied zip's declared uncompressed sizes via `unzip -v`
/// and throws if any entry — or the total — exceeds `limits`.  Runs
/// before extraction so a zip bomb can't waste disk on its way to being
/// rejected.  `unzip -v` parses table-of-entries delimited by a pair of
/// dashed separator lines; each entry has seven space-separated columns
/// (Length, Method, Size, Cmpr, Date, Time, CRC-32) before the name.
func validateZipUploadSize(
    zipPath: String, limits: ZipUploadLimits = .default
) async throws(ZipUploadValidationError) {
    let result: ZipProcessResult
    do {
        result = try await runZipProcess(
            executablePath: "/usr/bin/unzip",
            arguments: ["-v", zipPath]
        )
    } catch {
        throw ZipUploadValidationError.inspectionFailed
    }
    guard result.terminationStatus == 0,
        let text = String(data: result.stdout, encoding: .utf8)
    else {
        throw ZipUploadValidationError.inspectionFailed
    }

    var total = 0
    for (name, length) in zipVerboseListingRows(text) {
        if length > limits.maxEntryUncompressedBytes {
            throw ZipUploadValidationError.entrySizeExceeded(
                name: name, actualBytes: length,
                limitBytes: limits.maxEntryUncompressedBytes
            )
        }
        total += length
        if total > limits.maxTotalUncompressedBytes {
            throw ZipUploadValidationError.totalSizeExceeded(
                actualBytes: total,
                limitBytes: limits.maxTotalUncompressedBytes
            )
        }
    }
}

/// The rows of `unzip -v` output, in order: each entry's name and declared
/// uncompressed length. The rows sit between a pair of dashed separator lines,
/// and each has seven space-separated columns (Length, Method, Size, Cmpr,
/// Date, Time, CRC-32) before the name. The name is the remaining columns
/// joined by one space, so a name with a run of spaces, or with leading
/// spaces, does not come back as it is stored.
func zipVerboseListingRows(_ text: String) -> [(name: String, length: Int)] {
    var rows: [(name: String, length: Int)] = []
    var inEntries = false
    for line in text.split(separator: "\n").map(String.init) {
        if line.hasPrefix("--------") {
            inEntries.toggle()
            continue
        }
        guard inEntries else { continue }
        let parts =
            line.trimmingCharacters(in: .whitespaces)
            .split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
        guard parts.count >= 8, let length = Int(parts[0]) else { continue }
        rows.append((parts.dropFirst(7).joined(separator: " "), length))
    }
    return rows
}

/// The byte count `extractZipEntry` would return for each of `entryNames`,
/// read from the zip's directory instead of by decompressing every entry into
/// memory. A name is in the result only when the answer is certain to be the
/// same:
///
/// - `unzip -t` must test every name cleanly. That proves each name matches a
///   stored entry literally and that the entry decompresses with a good CRC,
///   which is when `unzip -p` succeeds. One failure leaves the result empty.
/// - The name must appear exactly once in the `unzip -v` table. A name shown
///   twice (duplicate entries, or two names that print the same) is left out.
/// - Its length must be under the 64 MiB that `unzip -p` output is capped at,
///   past which `extractZipEntry` returns nil.
///
/// A name left out is for the caller to extract, as before.
func verifiedZipEntrySizes(zipPath: String, entryNames: [String]) async -> [String: Int] {
    guard !entryNames.isEmpty,
        let tested = try? await runZipProcess(
            executablePath: "/usr/bin/unzip",
            arguments: ["-tqq", zipPath] + entryNames.map(unzipLiteralPattern)
        ),
        tested.terminationStatus == 0,
        let listed = try? await runZipProcess(
            executablePath: "/usr/bin/unzip",
            arguments: ["-v", zipPath]
        ),
        listed.terminationStatus == 0,
        let text = String(data: listed.stdout, encoding: .utf8)
    else { return [:] }

    let rows = zipVerboseListingRows(text)
    let timesShown = Dictionary(rows.map { ($0.name, 1) }, uniquingKeysWith: +)
    let lengths = Dictionary(rows.map { ($0.name, $0.length) }, uniquingKeysWith: { first, _ in first })
    let wanted = Set(entryNames)
    return lengths.filter { name, length in
        wanted.contains(name) && timesShown[name] == 1
            && length < ZipUploadLimits.default.maxEntryUncompressedBytes
    }
}

struct RunnerSetupPackage {
    let testSuites: [ConfiguredSuiteEntry]
    let hasMakefile: Bool
}

/// Why `listZipEntriesStrictly` could not list a zip.
enum ZipListingError: Error, CustomStringConvertible {
    /// `unzip` could not be started, or its output could not be read.
    case unzipFailed(path: String)
    /// `unzip` ran and refused the file: it is missing, corrupt or truncated.
    case unreadable(path: String, exitStatus: Int32)

    var description: String {
        switch self {
        case .unzipFailed(let path):
            return "Could not run unzip on \(path)"
        case .unreadable(let path, let exitStatus):
            return "\(path) is not a readable zip archive (unzip exited \(exitStatus))"
        }
    }
}

/// The zip's file entries, or `[]` when it cannot be read.
///
/// For grading, rendering and editing paths, which must not fail on a damaged
/// archive. A caller that must tell a corrupt zip from an empty one uses
/// `listZipEntriesStrictly`.
func listZipEntries(zipPath: String) async -> [String] {
    (try? await listZipEntriesStrictly(zipPath: zipPath)) ?? []
}

/// The zip's file entries. A valid empty archive gives `[]`; a file that
/// `unzip` cannot read throws.
///
/// `unzip -Z1` exits 1 and prints "Empty zipfile." for the valid empty
/// archive (the bare end-of-central-directory record that `writeEmptyZip`
/// emits). Any other non-zero exit is an unreadable file: Info-ZIP exits 9 when
/// it finds no end-of-central-directory record, as for a 0-byte or truncated
/// zip.
func listZipEntriesStrictly(zipPath: String) async throws(ZipListingError) -> [String] {
    let result: ZipProcessResult
    do {
        result = try await runZipProcess(
            executablePath: "/usr/bin/unzip",
            arguments: ["-Z1", zipPath]
        )
    } catch {
        throw .unzipFailed(path: zipPath)
    }
    guard let text = String(data: result.stdout, encoding: .utf8) else {
        throw .unzipFailed(path: zipPath)
    }
    if result.terminationStatus == 1,
        text.trimmingCharacters(in: .whitespacesAndNewlines) == "Empty zipfile."
    {
        return []
    }
    guard result.terminationStatus == 0 else {
        throw .unreadable(path: zipPath, exitStatus: result.terminationStatus)
    }
    return
        text
        .split(separator: "\n")
        .map(String.init)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .map { $0.hasPrefix("./") ? String($0.dropFirst(2)) : $0 }
        .filter { !$0.isEmpty && !$0.hasSuffix("/") }
}

// MARK: - Script zip read/write helpers

/// Reads a single file from a test setup zip and returns it as a UTF-8 string.
/// Returns `nil` if the entry does not exist.
func readScriptFromZip(zipPath: String, filename: String) async -> String? {
    guard let data = await extractZipEntry(zipPath: zipPath, entryName: filename) else { return nil }
    return String(data: data, encoding: .utf8)
}

/// The most `unzip -p` reads that `extractZipEntries` keeps running at once.
let maxConcurrentZipEntryReads = 8

/// `extractZipEntry` for each of `entryNames`, with at most
/// `maxConcurrentZipEntryReads` running at once.
///
/// Each name is still read by its own `unzip -p`, exactly as a loop over
/// `extractZipEntry` reads it, so a symlink entry gives its link text and a
/// name is matched literally. Only the waiting overlaps. Nothing is
/// extracted to disk. A name that does not extract is absent from the result.
func extractZipEntries(zipPath: String, entryNames: some Sequence<String>) async -> [String: Data] {
    let names = Array(Set(entryNames))
    return await withTaskGroup(of: (String, Data?).self, returning: [String: Data].self) { group in
        var next = names.makeIterator()
        for _ in 0..<maxConcurrentZipEntryReads {
            guard let name = next.next() else { break }
            group.addTask { (name, await extractZipEntry(zipPath: zipPath, entryName: name)) }
        }
        var extracted: [String: Data] = [:]
        while let (name, data) = await group.next() {
            if let data { extracted[name] = data }
            if let following = next.next() {
                group.addTask { (following, await extractZipEntry(zipPath: zipPath, entryName: following)) }
            }
        }
        return extracted
    }
}

/// `readScriptFromZip` for each of `filenames`, read as `extractZipEntries`
/// reads them. A name with no UTF-8 text is absent, as a nil from
/// `readScriptFromZip` leaves it.
func readScriptsFromZip(zipPath: String, filenames: some Sequence<String>) async -> [String: String] {
    await extractZipEntries(zipPath: zipPath, entryNames: filenames)
        .compactMapValues { String(data: $0, encoding: .utf8) }
}

/// Replaces or adds a file in the test setup zip with new UTF-8 text content.
func updateScriptInZip(zipPath: String, filename: String, content: String) async throws {
    guard let contentData = content.data(using: .utf8) else {
        throw ScriptZipError.invalidUTF8
    }
    try await mutateSetupZip(zipPath: zipPath, writes: [filename: contentData], deletions: [])
}

/// Applies a batch of script writes and deletions to a test setup zip in a
/// single extract-then-repack cycle.  Cheaper than repeated single-file
/// updates when regenerating a whole pattern family at once.
///
/// - `writes`: filename → UTF-8 content.  Overwrites if the entry exists.
/// - `deletions`: filenames to remove.  Missing entries are silently ignored.
///   Applied before writes, so the same filename in both collections results
///   in the `writes` value winning.
func applyScriptChangesToZip(
    zipPath: String,
    writes: [String: String],
    deletions: [String]
) async throws {
    var data: [String: Data] = [:]
    for (filename, content) in writes {
        guard let contentData = content.data(using: .utf8) else {
            throw ScriptZipError.invalidUTF8
        }
        data[filename] = contentData
    }
    try await mutateSetupZip(zipPath: zipPath, writes: data, deletions: Set(deletions))
}

/// Removes a file from the test setup zip.
/// Throws `ScriptZipError.fileNotFound` if the entry does not exist.
func removeScriptFromZip(zipPath: String, filename: String) async throws {
    guard await listZipEntries(zipPath: zipPath).contains(filename) else {
        throw ScriptZipError.fileNotFound(filename)
    }
    try await mutateSetupZip(zipPath: zipPath, writes: [:], deletions: [filename])
}

/// The one way a test setup zip is rewritten: extract every entry that is not
/// deleted, apply the writes, repack into a temporary file next to the zip,
/// and move that file into place (#2491).
///
/// The three helpers above used to repack in place. Each deleted the live zip
/// first, so a failed `zip` left the setup with no zip at all; and each
/// skipped an entry that failed to extract, so a file could vanish from the
/// setup with no error. Now the live zip changes only when the new one is
/// complete, and an entry that cannot be extracted fails the edit.
///
/// Deletions apply before writes, so a name in both is written.
func mutateSetupZip(zipPath: String, writes: [String: Data], deletions: Set<String>) async throws {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory
        .appendingPathComponent("chickadee_zip_edit_\(UUID().uuidString)")
    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempDir) }

    for entry in await listZipEntries(zipPath: zipPath) where !deletions.contains(entry) {
        guard let data = await extractZipEntry(zipPath: zipPath, entryName: entry) else {
            throw ScriptZipError.extractFailed(entry)
        }
        try writeZipStagingFile(data, named: entry, in: tempDir)
    }
    for (filename, data) in writes {
        try writeZipStagingFile(data, named: filename, in: tempDir)
    }

    try await replaceSetupZip(zipPath: zipPath, withContentsOf: tempDir)
}

/// Packs `sourceDir` into a temporary zip next to `zipPath`, then moves it over
/// `zipPath`. The live zip is never deleted first, so a failed `zip` leaves it
/// as it was. The temporary file is in the same directory, so the move is a
/// rename on one file system and readers see either the old zip or the new one.
func replaceSetupZip(zipPath: String, withContentsOf sourceDir: URL) async throws {
    let fm = FileManager.default
    let stagedZip = URL(fileURLWithPath: zipPath + ".staged-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: stagedZip) }
    try await repackZipFromDirectory(zipPath: stagedZip.path, sourceDir: sourceDir)
    let liveZip = URL(fileURLWithPath: zipPath)
    if fm.fileExists(atPath: zipPath) {
        _ = try fm.replaceItemAt(liveZip, withItemAt: stagedZip)
    } else {
        try fm.moveItem(at: stagedZip, to: liveZip)
    }
}

private func writeZipStagingFile(_ data: Data, named name: String, in dir: URL) throws {
    let dest = dir.appendingPathComponent(name)
    try FileManager.default.createDirectory(
        at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: dest)
}

func extractZipEntry(zipPath: String, entryName: String) async -> Data? {
    guard
        let result = try? await runZipProcess(
            executablePath: "/usr/bin/unzip",
            arguments: ["-p", zipPath, unzipLiteralPattern(entryName)]
        ),
        result.terminationStatus == 0
    else { return nil }
    return result.stdout
}

/// `entryName` escaped so that `unzip` matches it literally.
///
/// `unzip` reads a member name as a wildcard pattern. Unescaped, `data[1].csv`
/// matches nothing, so the entry could not be read; and a name with `*` or `?`
/// can match several entries, whose contents `unzip -p` then joins (#2491).
func unzipLiteralPattern(_ entryName: String) -> String {
    var escaped = ""
    for character in entryName {
        if "\\[]*?".contains(character) { escaped.append("\\") }
        escaped.append(character)
    }
    return escaped
}

func createRunnerSetupZip(
    suiteFiles: [File],
    suiteConfigJSON: String?,
    zipPath: String
) async throws -> RunnerSetupPackage {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory.appendingPathComponent("chickadee_runner_setup_\(UUID().uuidString)")
    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempDir) }

    var seenNames: Set<String> = []
    var storedNameByIndex: [Int: String] = [:]
    for (index, file) in suiteFiles.enumerated() {
        let data = Data(file.data.readableBytesView)
        guard !data.isEmpty else { continue }
        let rawName = file.filename.isEmpty ? "suite-file-\(index + 1)" : file.filename
        let baseName = sanitizeSuiteFilename(rawName)
        let finalName: String
        if !seenNames.contains(baseName) {
            finalName = baseName
        } else {
            let ext = URL(fileURLWithPath: baseName).pathExtension
            let stem = runnerScriptStem(baseName)
            var suffix = 2
            var candidate = baseName
            while seenNames.contains(candidate) {
                candidate = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                suffix += 1
            }
            finalName = candidate
        }
        seenNames.insert(finalName)
        try data.write(to: tempDir.appendingPathComponent(finalName))
        storedNameByIndex[index] = finalName
    }

    // Neither assignment.ipynb nor solution.ipynb belong in the runner zip.
    //
    // assignment.ipynb is the starter template served to students via
    // JupyterLite (from notebooks/{setupID}/ on disk).  The runner doesn't
    // need it — the student provides their own submission.  Having it in the
    // working directory forces the runner to delete it before tests run so
    // grading scripts don't see two notebooks.
    //
    // solution.ipynb is persisted separately as a validation-submission
    // artifact.  Including it would produce duplicate .py definitions.

    let testSuites = try buildSuiteEntries(
        suiteFiles: suiteFiles,
        storedNameByIndex: storedNameByIndex,
        suiteConfigJSON: suiteConfigJSON
    )

    if storedNameByIndex.isEmpty {
        try writeEmptyZip(at: zipPath)
    } else {
        // Rebuilding an existing setup zip must start from a clean archive.
        // `zip -r existing.zip .` updates/adds entries but does not remove files
        // that are absent from the new source directory, which makes deleted
        // suite/support files reappear on the next edit. `replaceSetupZip`
        // packs into a new staged file and then moves it into place (#2491).
        do {
            try await replaceSetupZip(zipPath: zipPath, withContentsOf: tempDir)
        } catch {
            throw AppError.internalFailure(reason: "Failed to package setup zip")
        }
    }
    let hasMakefile = storedNameByIndex.values.contains {
        let n = $0.lowercased()
        return n == "makefile" || n == "gnumakefile"
    }
    return RunnerSetupPackage(testSuites: testSuites, hasMakefile: hasMakefile)
}

// MARK: - Support file extraction

/// `extractSupportFilesToSharedDirectory` for a stored setup, with the graded
/// scripts read from its own manifest.
///
/// The copy paths (course-bundle import, `clone_assignment`) use it. They used
/// to copy the zip without this step, so a copied assignment had no shared
/// directory: its students could not open its data files in the editor, and a
/// personalization expression that calls a support module failed with a
/// `NameError`.
func extractSupportFilesToSharedDirectory(
    for setup: APITestSetup,
    testSetupsDirectory: String
) async {
    guard let setupID = setup.id else { return }
    let testSuiteScripts = Set((setup.decodedManifest()?.testSuites ?? []).map(\.script))
    await extractSupportFilesToSharedDirectory(
        zipPath: setup.zipPath,
        setupID: setupID,
        testSuiteScripts: testSuiteScripts,
        testSetupsDirectory: testSetupsDirectory)
}

/// Extracts "support" files (zip entries that are neither test suite scripts nor the
/// canonical notebooks) to `{testSetupsDirectory}/shared/{setupID}/`.
///
/// Called after every test setup create/update so the shared directory always reflects
/// the current zip contents. The runner is unaffected — it re-extracts the full zip
/// to a temp directory per job.
func extractSupportFilesToSharedDirectory(
    zipPath: String,
    setupID: String,
    testSuiteScripts: Set<String>,
    testSetupsDirectory: String
) async {
    let reservedNames = reservedSetupEntryNames
    let allEntries = await listZipEntries(zipPath: zipPath)
    let supportNames = allEntries.filter {
        !testSuiteScripts.contains($0) && !reservedNames.contains($0)
    }

    let sharedDir = testSetupsDirectory + "shared/\(setupID)/"
    let fm = FileManager.default
    do {
        // Slice 5 of #461: also extract solution.ipynb's code cells
        // into `solution.py` so personalization expressions can `import
        // solution` and call the canonical helpers (e.g.
        // `solution.caesar_encode(...)`).  An instructor-uploaded
        // `solution.py` support file wins (writeSolutionPyIfNeeded
        // checks for existence first).
        let solutionData = await extractZipEntry(zipPath: zipPath, entryName: "solution.ipynb")

        // Preserve a solution-save-generated `solution.py` across the wipe.
        // It is written by the solution-save path (enqueueRunnerValidationSubmission)
        // and lives ONLY in the shared dir — never in the zip — so removing the
        // dir would otherwise drop it until the next solution save, breaking
        // `import solution` in expressions on the next edit. Skip preserving when
        // the zip itself carries the solution: `solution.ipynb` regenerates
        // `solution.py` below, and an instructor-uploaded `solution.py` support
        // file is in `supportNames` and re-copied — either way the zip stays
        // authoritative.
        let solutionPyPath = sharedDir + "solution.py"
        let zipCarriesSolution = solutionData != nil || allEntries.contains("solution.py")
        let preservedSolutionPy: String?
        if !zipCarriesSolution && fm.fileExists(atPath: solutionPyPath) {
            preservedSolutionPy = try? String(contentsOfFile: solutionPyPath, encoding: .utf8)
        } else {
            preservedSolutionPy = nil
        }

        // Always remove the stale shared dir before re-extracting so a support
        // file removed on edit doesn't linger (and so student symlinks to it
        // become visibly broken rather than silently stale).
        if fm.fileExists(atPath: sharedDir) {
            try fm.removeItem(atPath: sharedDir)
        }

        // Skip the dir creation when nothing's going to land in it.
        guard !supportNames.isEmpty || solutionData != nil || preservedSolutionPy != nil else { return }
        try fm.createDirectory(atPath: sharedDir, withIntermediateDirectories: true)
        for name in supportNames {
            guard let data = await extractZipEntry(zipPath: zipPath, entryName: name) else { continue }
            let destination = URL(fileURLWithPath: sharedDir + name)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: destination)
        }
        if let solutionData {
            SolutionNotebookExtractor.writeSolutionPyIfNeeded(
                notebookData: solutionData,
                sharedDirectory: sharedDir
            )
        } else if let preservedSolutionPy {
            // Restore the server-side-only solution.py the wipe removed.
            try preservedSolutionPy.write(toFile: solutionPyPath, atomically: true, encoding: .utf8)
        }
    } catch {
        // Non-fatal: support files are a convenience; log and continue.  A
        // label-constructed Logger routes through the bootstrapped logging
        // system, so this lands with the app's structured logs instead of
        // bypassing them via print (#1127).
        Logger(label: "codes.vapor.application")
            .warning("Failed to extract support files for \(setupID): \(error)")
    }
}
