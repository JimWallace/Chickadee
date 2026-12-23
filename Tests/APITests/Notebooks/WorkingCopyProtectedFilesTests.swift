// Tests/APITests/Notebooks/WorkingCopyProtectedFilesTests.swift
//
// The path rule of `WorkingCopyProtectedFiles.touchesProtected`, without a
// server: which paths the editor drive refuses. The routes that apply it are
// tested in `JupyterLiteContentsProtectedFilesTests`.

import Testing

@testable import APIServer

@Suite struct WorkingCopyProtectedFilesTests {
    /// The comparison ignores case on both sides: a support file that the zip
    /// names with capitals is the same file as its lower-case spelling.
    @Test(arguments: ["data/cases.csv", "DATA/CASES.CSV", "Data/Cases.csv", "data", "data/cases.csv/x"])
    func aCapitalizedProvidedFileIsProtectedInAnyCase(path: String) {
        #expect(WorkingCopyProtectedFiles.touchesProtected(path, in: ["Data/Cases.csv"]), "\(path)")
    }

    /// A name that only starts like a provided file, or like a submission
    /// record, is the student's own. Only a whole path segment matches.
    @Test(arguments: [
        "cases.csv.bak", "cases", "case", "li", "lib2/x.py", "lib/helper.py.orig", "libs",
        "view-notes.txt", "preview-tok.txt", "sub/view-sub_1.ipynb", "my-view-sub_1.ipynb",
    ])
    func aNameThatOnlySharesAPrefixIsNotProtected(path: String) {
        #expect(
            !WorkingCopyProtectedFiles.touchesProtected(path, in: ["cases.csv", "lib/helper.py"]), "\(path)")
    }

    /// Below a submission record is protected too, as below a provided file.
    @Test(arguments: ["view-sub_1.ipynb/x", "preview-tok.ipynb/a/b"])
    func aPathBelowASubmissionRecordIsProtected(path: String) {
        #expect(WorkingCopyProtectedFiles.touchesProtected(path, in: []), "\(path)")
    }
}
