// Tests/APITests/Personalization/CourseDatasetErrorTests.swift
//
// The user-facing text of each `CourseDatasetError`. The web panel and the MCP
// tools show the description as it is, so each case must carry its values (a
// slug, a filename, a version, a size and its limit, the users of a file) into
// the text, and a wrapped error must keep its own description.

import Core
import Testing

@testable import APIServer

@Suite struct CourseDatasetErrorTests {

    static let cases: [(CourseDatasetError, String)] = [
        (
            .invalidSlug("Bad Slug"),
            "'Bad Slug' is not a valid dataset slug. Use 1 to 64 lowercase letters, digits and hyphens, "
                + "starting and ending with a letter or a digit."
        ),
        (.slugTaken("vitals"), "This course already has a dataset with the slug 'vitals'."),
        (.invalidName, "A dataset needs a name of 1 to 200 characters."),
        (
            .invalidFilename("data.txt"),
            "'data.txt' is not a valid dataset filename. Use a bare filename that ends in .csv."
        ),
        (
            .invalidFHIRFilename("obs.csv"),
            "'obs.csv' is not a valid filename for a FHIR NDJSON dataset. Use a bare filename that ends in "
                + ".ndjson. A dataset keeps the format it was created with."
        ),
        (.notUTF8, "The file is not UTF-8 text. A library dataset is a CSV or a FHIR NDJSON file."),
        (.notFHIR(.empty), FHIRDatasetIssue.empty.description),
        (
            .tooLarge(sizeBytes: 300, limitBytes: 100),
            "The file is 300 bytes. A library dataset version can be at most 100 bytes."
        ),
        (.notATable(.noHeader), DatasetDictionary.ProfileError.noHeader.description),
        (
            .duplicateVersion(of: 3),
            "These bytes are the same as version 3. Nothing changed, so no version was added."
        ),
        (.unknownVersion(7), "This dataset has no version 7."),
        (.dictionary("The column 'age' is not in the file."), "The column 'age' is not in the file."),
        (
            .missingGovernance,
            "Add a provenance and a licence before you publish this dataset. Students see both on the Data page."
        ),
        (
            .governanceRequiredWhilePublished,
            "A published dataset must keep its provenance and its licence. Unpublish it first."
        ),
        (.inUse(by: ["A1B2C3", "D4E5F6"]), "This dataset is attached to A1B2C3, D4E5F6. Detach it first."),
        (
            .versionNumberContended,
            "Other uploads to this dataset took every version number this upload tried. Upload it again."
        ),
        (.datasetGone, "This dataset was deleted from the course library."),
        (
            .wrongCourse,
            "This dataset belongs to another course. Attach a dataset from this assignment's own course."
        ),
        (.unreadableManifest, "The assignment's manifest could not be read, so nothing was changed."),
        (.unreadableFile("vitals.csv"), "'vitals.csv' could not be read from the assignment's files."),
        (
            .notASupportFile("test_a.py"),
            "'test_a.py' is a test, a notebook or a grader-only file. Only a support data file can come from "
                + "the course library."
        ),
        (
            .fileTaken("vitals.csv"),
            "This assignment already has a file named 'vitals.csv'. Choose another name, or move that file "
                + "to the course library instead."
        ),
        (
            .alreadyAttached("vitals.csv"),
            "'vitals.csv' is already attached from the course library. Update it to another version instead."
        ),
        (.notAttached("vitals.csv"), "'vitals.csv' was not attached from the course library."),
        (.alreadyAtVersion(4), "The file is already at version 4."),
        (.attachmentIssue("The file is pinned by a check."), "The file is pinned by a check."),
        (
            .fileInUse("vitals.csv", by: ["test_a.py", "c1"]),
            "'vitals.csv' is used by test_a.py, c1. Remove that use first, or keep the file."
        ),
        (.bundledDatasetEmpty("vitals"), "The bundle's dataset 'vitals' has no version."),
        (
            .bundledVersionNumbers("vitals"),
            "The bundle's dataset 'vitals' has a version number twice, or one below 1."
        ),
        (
            .bundledVersionMismatch(slug: "vitals", version: 2),
            "The bundle's file for version 2 of dataset 'vitals' is not the file the bundle names."
        ),
    ]

    @Test(arguments: cases)
    func eachErrorShowsItsOwnValuesInItsText(error: CourseDatasetError, message: String) {
        #expect(error.description == message)
    }
}
