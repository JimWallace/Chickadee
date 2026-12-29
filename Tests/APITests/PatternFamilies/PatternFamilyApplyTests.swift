// Tests/APITests/PatternFamilies/PatternFamilyApplyTests.swift
//
// Split from PatternFamilyTests.swift.  See PatternFamilyTestCase.swift
// for shared family fixtures (bmiFamily, approxFamily,
// notebookVariablesFamily, helloPrintsFamily) and the Fixture plumbing
// helpers (makeFixture, writeEmptyZip, etc.).

import Core
import Fluent
import Foundation
import Testing
import Vapor

@testable import APIServer

@Suite struct PatternFamilyApplyTests {

    // MARK: - applyPatternFamilies integration

    @Test func apply_addFamilyWritesScriptsAndChangesManifestHash() async throws {
        try await withPatternFamilyFixture { fixture in

            let before = try pfManifestCacheMaterial(fixture.setup)

            let result = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [pfBMIFamily()],
                on: fixture.app.db
            )

            let after = try pfManifestCacheMaterial(fixture.setup)
            #expect(
                before != after, "Adding a family must change the manifest bytes so the runner cache key invalidates")

            #expect(
                result.writtenFiles.sorted() == [
                    "publictest_bmi_category_01.py",
                    "publictest_bmi_category_02.py",
                    "publictest_bmi_category_03.py",
                    // Auto-existence guard (Phase 1): one extra generated file
                    // per function-calling family, that the cases depend on.
                    "publictest_bmi_category_exists.py",
                ])
            #expect(result.deletedFiles.isEmpty)

            // Zip actually contains the generated files.
            let entries = await Set(listZipEntries(zipPath: fixture.setup.zipPath))
            for f in result.writtenFiles {
                #expect(entries.contains(f), "Zip missing generated file \(f)")
            }

            // Manifest carries the family spec + generatedBy tags on entries.
            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(props.patternFamilies.count == 1)
            #expect(props.patternFamilies[0].id == "bmi_category")
            // 3 cases + 1 existence guard, all tagged generatedBy the family.
            let generatedEntries = props.testSuites.filter { $0.generatedBy != nil }
            #expect(generatedEntries.count == 4)
            for entry in generatedEntries {
                #expect(entry.generatedBy == "bmi_category")
            }
            // The guard is 0 points and the cases each depend on it.
            let guardEntry = try #require(generatedEntries.first { $0.script == pfGuardFilename("bmi_category") })
            #expect(guardEntry.points == 0)
            for entry in generatedEntries where entry.script != guardEntry.script {
                #expect(entry.dependsOn.contains(guardEntry.script))
            }

        }
    }

    /// The /edit/save flow rebuilds the zip + manifest from the visible UI
    /// suite rows (which filter out generated scripts) and then re-applies
    /// pattern families.  This test simulates that sequence and verifies that
    /// families survive a zip+manifest rebuild: the family spec persists in
    /// the manifest, generated .py files land back in the zip, and the
    /// manifest's testSuites carry `generatedBy` tags.  Regression guard for
    /// the v0.4.76 bug where families silently vanished on Save.
    @Test func apply_surviveEditSaveManifestRebuild() async throws {
        try await withPatternFamilyFixture { fixture in

            // Seed: one raw script + one family.
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_handmade.py",
                content: "# handmade\npassed('ok')\n"
            )
            let rawEntry = ConfiguredSuiteEntry(
                script: "publictest_handmade.py", tier: "public", order: 1,
                dependsOn: [], points: 1, displayName: nil
            )
            fixture.setup.manifest = try makeWorkerManifestJSON(
                testSuites: [rawEntry], includeMakefile: false,
                language: .python, languageDeclared: true
            )
            try await fixture.setup.save(on: fixture.app.db)
            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [pfBMIFamily()], on: fixture.app.db
            )

            // Sanity: both raw + generated present before the rebuild.
            let beforeEntries = await Set(listZipEntries(zipPath: fixture.setup.zipPath))
            #expect(beforeEntries.contains("publictest_handmade.py"))
            #expect(beforeEntries.contains("publictest_bmi_category_01.py"))

            // Simulate /edit/save: rewrite the zip from "visible" rows only
            // (raw scripts) — this intentionally drops the generated .py files
            // from the zip, matching what createRunnerSetupZip does.  Then
            // rebuild the manifest forwarding the existing pattern families,
            // and re-apply them to restore generated files.
            let existingFamilies = try pfDecodeManifest(fixture.setup.manifest).patternFamilies
            #expect(existingFamilies.count == 1, "family must survive into the existing manifest")

            // Nuke generated files from the zip (simulating the full zip rewrite).
            for f in patternFamilyAllGeneratedFilenames(existingFamilies[0], language: .python) {
                try? await removeScriptFromZip(zipPath: fixture.setup.zipPath, filename: f)
            }
            fixture.setup.manifest = try makeWorkerManifestJSON(
                testSuites: [rawEntry], includeMakefile: false,
                patternFamilies: existingFamilies,
                language: .python, languageDeclared: true
            )
            try await fixture.setup.save(on: fixture.app.db)

            // Re-apply — this is the fix in saveEditedAssignment.
            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: existingFamilies, on: fixture.app.db
            )

            // After the simulated save: raw + generated both present, family
            // spec persisted, testSuites entries carry generatedBy tags.
            let afterEntries = await Set(listZipEntries(zipPath: fixture.setup.zipPath))
            #expect(
                afterEntries.contains("publictest_handmade.py"),
                "Raw script must survive")
            #expect(
                afterEntries.contains("publictest_bmi_category_01.py"),
                "Generated script must be restored by applyPatternFamilies")
            #expect(afterEntries.contains("publictest_bmi_category_02.py"))
            #expect(afterEntries.contains("publictest_bmi_category_03.py"))

            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(props.patternFamilies.count == 1)
            #expect(props.patternFamilies[0].id == "bmi_category")
            // 3 cases + the existence guard, restored by applyPatternFamilies.
            let generatedEntries = props.testSuites.filter { $0.generatedBy != nil }
            #expect(generatedEntries.count == 4)
            #expect(afterEntries.contains(pfGuardFilename("bmi_category")), "Existence guard restored")
            // Each generated entry's display name must carry the case label so
            // the student result view shows distinct, labelled test rows.
            let names = Set(generatedEntries.compactMap(\.name))
            #expect(names.contains("BMI < 18.5 is underweight"))
            #expect(names.contains("BMI = 18.5 is normal"))
            #expect(names.contains("BMI >= 30 is obese"))

        }
    }

    @Test func apply_removingCaseDeletesItsScript() async throws {
        try await withPatternFamilyFixture { fixture in

            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [pfBMIFamily()], on: fixture.app.db)

            // Re-apply with case "02" removed.
            let reduced = PatternFamily(
                id: "bmi_category", name: "BMI Category Boundaries",
                kind: .boundaryEquality, functionName: "bmi_category",
                paramNames: ["bmi"],
                defaults: PatternDefaults(hint: "hint"),
                cases: pfBMIFamily().cases.filter { $0.key != "02" }
            )

            let result = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [reduced], on: fixture.app.db)
            #expect(result.deletedFiles == ["publictest_bmi_category_02.py"])
            let entries = await Set(listZipEntries(zipPath: fixture.setup.zipPath))
            #expect(entries.contains("publictest_bmi_category_02.py") == false)
            #expect(entries.contains("publictest_bmi_category_01.py"))

        }
    }

    @Test func apply_removingEntireFamilyCleansUpAllItsScripts() async throws {
        try await withPatternFamilyFixture { fixture in

            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [pfBMIFamily()], on: fixture.app.db)

            let result = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [], on: fixture.app.db)
            // 3 cases + the existence guard all removed.
            #expect(result.deletedFiles.count == 4)
            #expect(result.deletedFiles.contains(pfGuardFilename("bmi_category")))

            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(props.patternFamilies.isEmpty)
            #expect(props.testSuites.contains { $0.generatedBy != nil } == false)

        }
    }

    @Test func apply_preservesHandWrittenScripts() async throws {
        try await withPatternFamilyFixture { fixture in

            // Pre-seed a hand-written script before applying a family.
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_handmade.py",
                content: "# handmade\npassed('ok')\n"
            )
            fixture.setup.manifest = try #require(
                updateManifestAddingScript(
                    manifestJSON: fixture.setup.manifest,
                    entry: ConfiguredSuiteEntry(
                        script: "publictest_handmade.py", tier: "public", order: 1,
                        dependsOn: [], points: 1, displayName: nil, generatedBy: nil
                    )
                ))
            try await fixture.setup.save(on: fixture.app.db)

            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [pfBMIFamily()], on: fixture.app.db)

            let entries = await Set(listZipEntries(zipPath: fixture.setup.zipPath))
            #expect(
                entries.contains("publictest_handmade.py"),
                "Hand-written scripts must survive a family apply")

            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(props.testSuites.contains { $0.script == "publictest_handmade.py" && $0.generatedBy == nil })

        }
    }

    @Test func apply_rejectsFilenameCollisionAndLeavesSetupUnchanged() async throws {
        try await withPatternFamilyFixture { fixture in

            // Create a hand-written file that will collide with a generated name.
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_bmi_category_01.py",
                content: "# handmade clash\npassed('ok')\n"
            )
            fixture.setup.manifest = try #require(
                updateManifestAddingScript(
                    manifestJSON: fixture.setup.manifest,
                    entry: ConfiguredSuiteEntry(
                        script: "publictest_bmi_category_01.py", tier: "public", order: 1,
                        dependsOn: [], points: 1, displayName: nil
                    )
                ))
            try await fixture.setup.save(on: fixture.app.db)
            let manifestBefore = fixture.setup.manifest
            let zipEntriesBefore = await Set(listZipEntries(zipPath: fixture.setup.zipPath))

            do {
                _ = try await applyPatternFamilies(
                    to: fixture.setup, nextFamilies: [pfBMIFamily()], on: fixture.app.db)
                Issue.record("Expected validation to reject the family")
            } catch let abort as any AbortError {
                #expect("\(abort.reason)".contains("hand-written script"))
            }
            #expect(fixture.setup.manifest == manifestBefore, "Failed validation must not mutate the manifest")
            await #expect(
                Set(listZipEntries(zipPath: fixture.setup.zipPath)) == zipEntriesBefore,
                "Failed validation must not mutate the zip")

        }
    }

    // MARK: - family:<id> dependency expansion

    /// The same expansion, in a language that is not Python — parameterised
    /// over `allCases` so a seventh language is covered by existing.
    ///
    /// THE DEFECT THIS PINS. `buildConfiguredSuiteEntries` computed the
    /// filenames a `family:<id>` token expands to by calling
    /// `generatedScriptFilename` with no language argument, taking the
    /// `.python` default — while the suite entries beside them were rendered
    /// WITH the language. So an R assignment persisted
    /// `dependsOn: ["publictest_bmi_category_01.py"]` next to a suite entry
    /// named `publictest_bmi_category_01.R`, and the dependency named a file
    /// that does not exist: a family prerequisite silently did nothing in five
    /// of the six languages.
    ///
    /// It went unseen because the test above — the only one covering this
    /// path — is Python, where the bug is invisible by construction. That is
    /// the shape `RawScriptVariableInliningTests` records for the banner
    /// defect too: coverage that exercised precisely the set where the bug
    /// does not appear.
    @Test(arguments: AssignmentLanguage.allCases)
    func apply_expandsFamilyRefToTheAssignmentsOwnExtension(
        _ language: AssignmentLanguage
    ) async throws {
        try await withPatternFamilyFixture { fixture in
            // Declare the language on the manifest — step 0 of resolution, and
            // what a real save records. Patched into the JSON rather than set
            // on the decoded value, because `TestProperties.language` is a
            // `let` (it is wire format, not a mutable field).
            let raw = Data(fixture.setup.manifest.utf8)
            var dict = try #require(
                try JSONSerialization.jsonObject(with: raw) as? [String: Any])
            dict["language"] = language.rawValue
            fixture.setup.manifest = try #require(
                String(
                    bytes: try JSONSerialization.data(withJSONObject: dict), encoding: .utf8))
            try await fixture.setup.save(on: fixture.app.db)

            let followup = "publictest_followup.\(language.generatedScriptExtension)"
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath, filename: followup,
                content: "\(language.lineCommentPrefix) followup\n")

            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [
                    // The target has to be legal in THIS language: Java has no
                    // free functions, so the bare name every other language
                    // uses is not something a Java family can express.
                    pfBMIFamily(functionName: pfValidFunctionTarget(for: language))
                ],
                authoredItems: [
                    .script(
                        AuthoredRawScript(
                            script: followup, tier: .pub, points: 1, displayName: nil,
                            dependsOn: ["family:bmi_category"])),
                    .family(id: "bmi_category", sectionID: nil),
                ],
                on: fixture.app.db
            )

            let saved = try pfDecodeManifest(fixture.setup.manifest)
            let entry = try #require(saved.testSuites.first { $0.script == followup })
            #expect(!entry.dependsOn.isEmpty, "the family token must expand to something")

            // The real assertion: every expanded dependency names a script the
            // suite actually contains. Comparing against the suite rather than
            // against a hand-built expected list is what makes this a test of
            // the invariant and not a second copy of the naming rule.
            let generated = Set(saved.testSuites.map(\.script))
            for dep in entry.dependsOn {
                #expect(
                    generated.contains(dep),
                    """
                    \(language.displayName): dependsOn names '\(dep)', which is not in the \
                    persisted suite \(generated.sorted()). A dependency on a file that does not \
                    exist never resolves, so the prerequisite silently does nothing.
                    """)
            }
        }
    }

    /// When a raw script declares `dependsOn: ["family:bmi_category"]`, the
    /// persisted manifest that reaches the runner must have that token
    /// expanded to the family's actual enabled generated filenames — the
    /// runner has no notion of families.
    @Test func apply_expandsFamilyRefOnRawScriptDep() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_followup.py",
                content: "# followup\npassed('ok')\n"
            )
            let rawEntry = AuthoredRawScript(
                script: "publictest_followup.py",
                tier: .pub, points: 1, displayName: nil,
                dependsOn: ["family:bmi_category"]
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [pfBMIFamily()],
                authoredItems: [.script(rawEntry), .family(id: "bmi_category", sectionID: nil)],
                on: fixture.app.db
            )

            let props = try pfDecodeManifest(fixture.setup.manifest)
            let followup = try #require(props.testSuites.first { $0.script == "publictest_followup.py" })
            #expect(
                Set(followup.dependsOn)
                    == Set([
                        "publictest_bmi_category_01.py",
                        "publictest_bmi_category_02.py",
                        "publictest_bmi_category_03.py",
                    ]), "family:<id> must expand to all enabled generated filenames")
            // No `family:` tokens must survive into the persisted manifest.
            for entry in props.testSuites {
                for dep in entry.dependsOn {
                    #expect(
                        dep.hasPrefix("family:") == false, "Persisted dep '\(dep)' must be a filename, not a family ref"
                    )
                }
            }

        }
    }

    /// A raw script carrying a per-test `timeLimitSeconds` override persists it
    /// onto the resulting `TestSuiteEntry`, and an `authoredItems == nil`
    /// re-apply (the family/check-modal save path) preserves it.
    @Test func apply_rawScriptTimeLimitPersistsAndSurvivesReapply() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_slow.py",
                content: "# slow\npassed('ok')\n"
            )
            let rawEntry = AuthoredRawScript(
                script: "publictest_slow.py",
                tier: .pub, points: 1, displayName: nil,
                dependsOn: [], timeLimitSeconds: 45
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [pfBMIFamily()],
                authoredItems: [.script(rawEntry), .family(id: "bmi_category", sectionID: nil)],
                on: fixture.app.db
            )

            // The override is persisted onto the raw entry; generated entries
            // inherit the default (nil).
            let props = try pfDecodeManifest(fixture.setup.manifest)
            let slow = try #require(props.testSuites.first { $0.script == "publictest_slow.py" })
            #expect(slow.timeLimitSeconds == 45)
            for generated in props.testSuites where generated.generatedBy != nil {
                #expect(generated.timeLimitSeconds == nil, "Generated entries inherit the default")
            }

            // Re-apply through the legacy (authoredItems == nil) path — the
            // family-modal save — which rebuilds AuthoredRawScript from the
            // existing manifest. The override must survive.
            let existingFamilies = props.patternFamilies
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: existingFamilies,
                on: fixture.app.db
            )
            let reapplied = try pfDecodeManifest(fixture.setup.manifest)
            let slowAfter = try #require(reapplied.testSuites.first { $0.script == "publictest_slow.py" })
            #expect(slowAfter.timeLimitSeconds == 45, "Override must survive an authoredItems==nil re-apply")
        }
    }

    /// A family with a `defaults.timeLimitSeconds` and one per-case override
    /// threads the resolved value onto every generated entry: the override case
    /// carries its own value, the others (and the existence guard) carry the
    /// family default. The values survive an `authoredItems == nil` re-apply.
    @Test func apply_familyAndPerCaseTimeLimitPropagateToGeneratedEntries() async throws {
        try await withPatternFamilyFixture { fixture in

            var cases = pfBMIFamily().cases
            // Case "02" overrides the family default with a longer limit.
            cases[1] = PatternCase(
                key: cases[1].key, label: cases[1].label,
                args: cases[1].args, expected: cases[1].expected,
                timeLimitSeconds: 120)
            let family = PatternFamily(
                id: "bmi_category", name: "BMI", kind: .boundaryEquality,
                functionName: "bmi_category", paramNames: ["bmi"],
                defaults: PatternDefaults(tier: .pub, points: 1, hint: "x", timeLimitSeconds: 30),
                cases: cases
            )

            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [family], on: fixture.app.db)

            func assertLimits(_ props: TestProperties, label: String) throws {
                let generated = props.testSuites.filter { $0.generatedBy != nil }
                #expect(generated.count == 4, "\(label): 3 cases + guard")
                let guardName = pfGuardFilename("bmi_category")
                // Guard inherits the family default.
                #expect(
                    generated.first { $0.script == guardName }?.timeLimitSeconds == 30,
                    "\(label): guard inherits the family default")
                // Override case carries 120.
                #expect(
                    generated.first { $0.script == "publictest_bmi_category_02.py" }?
                        .timeLimitSeconds == 120,
                    "\(label): per-case override wins")
                // The other two cases inherit the family default (30).
                #expect(
                    generated.first { $0.script == "publictest_bmi_category_01.py" }?
                        .timeLimitSeconds == 30)
                #expect(
                    generated.first { $0.script == "publictest_bmi_category_03.py" }?
                        .timeLimitSeconds == 30)
            }

            try assertLimits(try pfDecodeManifest(fixture.setup.manifest), label: "initial apply")

            // Re-apply through the legacy (authoredItems == nil) path — the
            // family-modal save — which reconstructs ordering from the manifest.
            let existing = try pfDecodeManifest(fixture.setup.manifest).patternFamilies
            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: existing, on: fixture.app.db)
            try assertLimits(try pfDecodeManifest(fixture.setup.manifest), label: "re-apply")
        }
    }

    /// A family with no time limits yields generated entries with nil
    /// (absent) `timeLimitSeconds` — they inherit the assignment-wide default.
    @Test func apply_familyWithoutTimeLimitsYieldsNilEntries() async throws {
        try await withPatternFamilyFixture { fixture in
            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [pfBMIFamily()], on: fixture.app.db)
            let props = try pfDecodeManifest(fixture.setup.manifest)
            for generated in props.testSuites where generated.generatedBy != nil {
                #expect(
                    generated.timeLimitSeconds == nil,
                    "A family with no limits must leave generated entries inheriting the default")
            }
        }
    }

    /// A notebook check carrying `timeLimitSeconds` threads the value onto its
    /// generated entry, including through the `authoredItems == nil` re-apply.
    @Test func apply_notebookCheckTimeLimitPropagatesToGeneratedEntry() async throws {
        try await withPatternFamilyFixture { fixture in
            let check = NotebookCheck(
                id: "figs", kind: .figureCount, tier: .pub, points: 1,
                timeLimitSeconds: 45, minFigures: 2)

            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [], nextChecks: [check],
                authoredItems: [.check(id: "figs", sectionID: nil)], on: fixture.app.db)

            func checkEntry(_ props: TestProperties) throws -> TestSuiteEntry {
                try #require(props.testSuites.first { $0.generatedByCheck == "figs" })
            }
            #expect(try checkEntry(try pfDecodeManifest(fixture.setup.manifest)).timeLimitSeconds == 45)

            // Re-apply via the legacy (authoredItems == nil) path.
            let existing = try pfDecodeManifest(fixture.setup.manifest).notebookChecks
            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [], nextChecks: existing, on: fixture.app.db)
            #expect(
                try checkEntry(try pfDecodeManifest(fixture.setup.manifest)).timeLimitSeconds == 45,
                "Check time limit must survive an authoredItems==nil re-apply")
        }
    }

    /// A data-frame check writes two files: its script and its expected-CSV
    /// sidecar. A re-apply that keeps the check deletes neither, and a
    /// re-apply that removes the check deletes both.
    @Test func apply_notebookCheckWritesItsScriptAndSidecarAndRemovalDeletesBoth() async throws {
        try await withPatternFamilyFixture { fixture in
            let expectedCSV = "age,bmi\n40,22.5\n"
            let check = NotebookCheck(
                id: "frame", kind: .dataFrameEquality, variable: "df", expectedCSV: expectedCSV)
            let script = generatedCheckFilename(checkID: "frame", tier: .pub, language: .python)
            let sidecar = expectedCSVSidecarFilename(checkID: "frame")

            let added = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [], nextChecks: [check],
                authoredItems: [.check(id: "frame", sectionID: nil)], on: fixture.app.db)
            #expect(added.writtenFiles == [sidecar, script].sorted())
            #expect(added.deletedFiles.isEmpty)
            let written = await extractZipEntries(zipPath: fixture.setup.zipPath, entryNames: [script, sidecar])
            #expect(written[sidecar] == Data(expectedCSV.utf8))
            #expect(written[script]?.isEmpty == false)

            let kept = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [], nextChecks: [check],
                authoredItems: [.check(id: "frame", sectionID: nil)], on: fixture.app.db)
            #expect(kept.deletedFiles.isEmpty, "A kept check must not delete its own sidecar")
            #expect(await extractZipEntry(zipPath: fixture.setup.zipPath, entryName: sidecar) != nil)

            let removed = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [], nextChecks: [], authoredItems: [], on: fixture.app.db)
            #expect(removed.deletedFiles == [sidecar, script].sorted())
            let entries = await Set(listZipEntries(zipPath: fixture.setup.zipPath))
            #expect(entries.contains(script) == false)
            #expect(entries.contains(sidecar) == false)
        }
    }

    /// A hand-written script in the authored items goes into the zip with the
    /// global inputs inlined.
    @Test func apply_writesAHandWrittenScriptWithItsGlobalInputsInlined() async throws {
        try await withPatternFamilyFixture { fixture in
            let body = "print(threshold)\n"
            let globals = [FamilyVariable(name: "threshold", value: .double(18.5))]
            let item = AuthoredRawScript(
                script: "publictest_raw.py", tier: .pub, points: 1, displayName: nil,
                dependsOn: [], content: body)

            let result = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [], authoredItems: [.script(item)],
                globalVariables: globals, on: fixture.app.db)

            let inlined = TestScriptVariablePrepender.prependToRawScript(
                body, variables: globals, language: .python)
            #expect(inlined != body)
            #expect(result.writtenFiles == ["publictest_raw.py"])
            #expect(await readScriptFromZip(zipPath: fixture.setup.zipPath, filename: "publictest_raw.py") == inlined)
        }
    }

    /// Family-level `dependsOn` propagates to every generated case, with
    /// family-ref tokens expanded to the referenced family's filenames.
    @Test func apply_familyLevelDepsExpandedAndInheritedByCases() async throws {
        try await withPatternFamilyFixture { fixture in

            // Seed a prereq raw script.
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_prereq.py",
                content: "# prereq\npassed('ok')\n"
            )
            let prereq = AuthoredRawScript(
                script: "publictest_prereq.py",
                tier: .pub, points: 1, displayName: nil, dependsOn: []
            )
            let family = PatternFamily(
                id: "bmi_category", name: "BMI", kind: .boundaryEquality,
                functionName: "bmi_category", paramNames: ["bmi"],
                defaults: PatternDefaults(hint: "x"),
                cases: pfBMIFamily().cases,
                dependsOn: ["publictest_prereq.py"]
            )

            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [family],
                authoredItems: [.script(prereq), .family(id: family.id, sectionID: nil)],
                on: fixture.app.db
            )

            let props = try pfDecodeManifest(fixture.setup.manifest)
            let generated = props.testSuites.filter { $0.generatedBy != nil }
            // 3 cases + the existence guard.
            #expect(generated.count == 4)
            // The guard inherits the family-level dep directly…
            let guardName = pfGuardFilename("bmi_category")
            let guardEntry = try #require(generated.first { $0.script == guardName })
            #expect(
                guardEntry.dependsOn == ["publictest_prereq.py"],
                "The existence guard inherits the family-level dependency")
            // …and every case depends on the guard, then inherits the dep.
            for g in generated where g.script != guardName {
                #expect(
                    g.dependsOn == [guardName, "publictest_prereq.py"],
                    "Every generated case gates on the guard, then inherits the family-level dep")
            }

        }
    }

    /// Regression: clearing a family's `dependsOn` propagates to its generated
    /// cases, so the prerequisite can then be removed.  Previously generated-row
    /// deps carried the prior manifest entry's deps forward, so a once-set
    /// family-level prerequisite (e.g. a hand-written `*_exists` script the
    /// family pointed at) stuck to every generated row forever — clearing
    /// `family.dependsOn` left it in place, and the script could never be
    /// deleted (its generated rows still depended on it → dangling reference).
    @Test func apply_clearingFamilyDepsDropsThemFromGeneratedCasesAndUnblocksDelete() async throws {
        try await withPatternFamilyFixture { fixture in
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_prereq.py",
                content: "# prereq\npassed('ok')\n"
            )
            let prereq = AuthoredRawScript(
                script: "publictest_prereq.py",
                tier: .pub, points: 1, displayName: nil, dependsOn: []
            )
            let withDep = PatternFamily(
                id: "bmi_category", name: "BMI", kind: .boundaryEquality,
                functionName: "bmi_category", paramNames: ["bmi"],
                cases: pfBMIFamily().cases,
                dependsOn: ["publictest_prereq.py"]
            )
            // 1. Save with the family pointing at the prereq — every generated
            //    row inherits it.
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [withDep],
                authoredItems: [.script(prereq), .family(id: "bmi_category", sectionID: nil)],
                on: fixture.app.db
            )
            let afterDep = try pfDecodeManifest(fixture.setup.manifest)
            #expect(
                afterDep.testSuites.contains {
                    $0.generatedBy != nil && $0.dependsOn.contains("publictest_prereq.py")
                },
                "precondition: generated rows inherit the family-level prereq")

            // 2. Clear the family's deps — every generated row must drop the
            //    prereq (this is the assertion that failed before the fix).
            let cleared = PatternFamily(
                id: "bmi_category", name: "BMI", kind: .boundaryEquality,
                functionName: "bmi_category", paramNames: ["bmi"],
                cases: pfBMIFamily().cases,
                dependsOn: []
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [cleared],
                authoredItems: [.script(prereq), .family(id: "bmi_category", sectionID: nil)],
                on: fixture.app.db
            )
            let afterClear = try pfDecodeManifest(fixture.setup.manifest)
            #expect(
                afterClear.testSuites.allSatisfy { !$0.dependsOn.contains("publictest_prereq.py") },
                "clearing family.dependsOn drops the prereq from every generated row")

            // 3. With nothing depending on it, the prereq can now be removed —
            //    the save's post-expansion dependency validation no longer
            //    rejects it as a dangling reference.
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [cleared],
                authoredItems: [.family(id: "bmi_category", sectionID: nil)],
                on: fixture.app.db
            )
            let afterRemove = try pfDecodeManifest(fixture.setup.manifest)
            #expect(!afterRemove.testSuites.contains { $0.script == "publictest_prereq.py" })
            #expect(
                afterRemove.testSuites.allSatisfy { !$0.dependsOn.contains("publictest_prereq.py") })
        }
    }

    /// Removing a family drops `family:<id>` tokens from other entries'
    /// dependsOn — no dangling refs remain.
    @Test func apply_removingFamilyClearsFamilyRefsFromOtherEntries() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_followup.py",
                content: "# followup\npassed('ok')\n"
            )
            let followup = AuthoredRawScript(
                script: "publictest_followup.py",
                tier: .pub, points: 1, displayName: nil,
                dependsOn: ["family:bmi_category"]
            )
            // First apply with the family present.
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [pfBMIFamily()],
                authoredItems: [.script(followup), .family(id: "bmi_category", sectionID: nil)],
                on: fixture.app.db
            )
            // Now remove the family: the raw script's dependsOn has to drop the
            // dangling filenames (and since no family remains, expansion emits nothing).
            let followupNoFamilyRef = AuthoredRawScript(
                script: "publictest_followup.py",
                tier: .pub, points: 1, displayName: nil, dependsOn: []
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [],
                authoredItems: [.script(followupNoFamilyRef)],
                on: fixture.app.db
            )
            let props = try pfDecodeManifest(fixture.setup.manifest)
            let entry = try #require(props.testSuites.first { $0.script == "publictest_followup.py" })
            #expect(entry.dependsOn.isEmpty)
            #expect(props.patternFamilies.isEmpty)

        }
    }

    /// The authored-graph cycle detector rejects script→family→script cycles.
    @Test func apply_rejectsScriptFamilyScriptCycle() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_a.py", content: "passed('ok')\n"
            )
            // Cycle: a → family:bmi → a
            let a = AuthoredRawScript(
                script: "publictest_a.py",
                tier: .pub, points: 1, displayName: nil,
                dependsOn: ["family:bmi_category"]
            )
            let family = PatternFamily(
                id: "bmi_category", name: "BMI", kind: .boundaryEquality,
                functionName: "bmi_category", paramNames: ["bmi"],
                defaults: PatternDefaults(),
                cases: pfBMIFamily().cases,
                dependsOn: ["publictest_a.py"]
            )

            do {
                _ = try await applyPatternFamilies(
                    to: fixture.setup,
                    nextFamilies: [family],
                    authoredItems: [.script(a), .family(id: family.id, sectionID: nil)],
                    on: fixture.app.db
                )
                Issue.record("Expected cycle to be rejected")
            } catch let abort as any AbortError {
                #expect(
                    "\(abort.reason)".contains("cycle"),
                    "Expected cycle error, got: \(abort.reason)")
            }

        }
    }

    /// Family-to-family cycles are rejected too.
    @Test func apply_rejectsFamilyFamilyCycle() async throws {
        try await withPatternFamilyFixture { fixture in

            let fa = PatternFamily(
                id: "fa", name: "fa", kind: .boundaryEquality,
                functionName: "fa", paramNames: ["x"],
                cases: [PatternCase(key: "01", label: "a", args: [.int(1)], expected: .int(1))],
                dependsOn: ["family:fb"]
            )
            let fb = PatternFamily(
                id: "fb", name: "fb", kind: .boundaryEquality,
                functionName: "fb", paramNames: ["x"],
                cases: [PatternCase(key: "01", label: "b", args: [.int(1)], expected: .int(1))],
                dependsOn: ["family:fa"]
            )
            do {
                _ = try await applyPatternFamilies(
                    to: fixture.setup,
                    nextFamilies: [fa, fb],
                    authoredItems: [.family(id: "fa", sectionID: nil), .family(id: "fb", sectionID: nil)],
                    on: fixture.app.db
                )
                Issue.record("Expected cycle to be rejected")
            } catch let abort as any AbortError {
                #expect("\(abort.reason)".contains("cycle"))
            }

        }
    }

    /// Self-referential families (`family: F depends on family:F`) are rejected.
    @Test func apply_rejectsSelfReferentialFamily() async throws {
        try await withPatternFamilyFixture { fixture in

            let f = PatternFamily(
                id: "loop", name: "loop", kind: .boundaryEquality,
                functionName: "loop", paramNames: ["x"],
                cases: [PatternCase(key: "01", label: "a", args: [.int(1)], expected: .int(1))],
                dependsOn: ["family:loop"]
            )
            do {
                _ = try await applyPatternFamilies(
                    to: fixture.setup, nextFamilies: [f],
                    authoredItems: [.family(id: "loop", sectionID: nil)], on: fixture.app.db)
                Issue.record("Expected self-ref to be rejected")
            } catch let abort as any AbortError {
                #expect("\(abort.reason)".contains("itself") || "\(abort.reason)".contains("cycle"))
            }

        }
    }

    /// Referencing a family id that doesn't exist yields a readable error.
    @Test func apply_rejectsUnknownFamilyRef() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_a.py", content: "passed('ok')\n"
            )
            let a = AuthoredRawScript(
                script: "publictest_a.py",
                tier: .pub, points: 1, displayName: nil,
                dependsOn: ["family:does_not_exist"]
            )
            do {
                _ = try await applyPatternFamilies(
                    to: fixture.setup,
                    nextFamilies: [],
                    authoredItems: [.script(a)],
                    on: fixture.app.db
                )
                Issue.record("Expected unknown-family-ref rejection")
            } catch let abort as any AbortError {
                #expect("\(abort.reason)".contains("does_not_exist"))
            }

        }
    }

    // MARK: - Editable family points round-trip

    /// When `family.defaults.points` is non-default, every generated
    /// `TestSuiteEntry.points` in the manifest must carry it — this is
    /// how the suite editor's family-row Pts input propagates.
    @Test func apply_familyDefaultPointsPropagatesToGeneratedEntries() async throws {
        try await withPatternFamilyFixture { fixture in

            var family = pfBMIFamily()
            family = PatternFamily(
                id: family.id, name: family.name, kind: family.kind,
                functionName: family.functionName, paramNames: family.paramNames,
                defaults: PatternDefaults(tier: .pub, points: 5, hint: family.defaults.hint),
                cases: family.cases
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup, nextFamilies: [family], on: fixture.app.db)
            let props = try pfDecodeManifest(fixture.setup.manifest)
            let generated = props.testSuites.filter { $0.generatedBy != nil }
            #expect(generated.count == 4)  // 3 cases + existence guard
            let guardName = pfGuardFilename("bmi_category")
            for entry in generated where entry.script != guardName {
                #expect(entry.points == 5, "family.defaults.points=5 must propagate to every generated case")
            }
            // The guard gates rather than grades — always 0 points, regardless
            // of the family's points default.
            #expect(generated.first { $0.script == guardName }?.points == 0)

        }
    }

    // MARK: - Authored order preservation (ordering regression guard)

    /// Given authored `[script_a, family(3 cases), script_b]`, the final
    /// `testSuites` array must be `[script_a, family_01, family_02,
    /// family_03, script_b]` in that exact order.  `topologicallySorted`
    /// must not reorder entries that have no dependencies.  Pins the
    /// invariant that made the v0.4.79 "generated rows render at end"
    /// observation a legacy-manifest issue rather than a new-code bug.
    @Test func apply_authoredOrderPreservedInManifestAndOutcomes() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_a.py", content: "passed('a')\n"
            )
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_b.py", content: "passed('b')\n"
            )
            let a = AuthoredRawScript(
                script: "publictest_a.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            let b = AuthoredRawScript(
                script: "publictest_b.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [pfBMIFamily()],
                authoredItems: [.script(a), .family(id: "bmi_category", sectionID: nil), .script(b)],
                on: fixture.app.db
            )
            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(
                props.testSuites.map(\.script) == [
                    "publictest_a.py",
                    // Existence guard sorts in just ahead of the cases it gates.
                    "publictest_bmi_category_exists.py",
                    "publictest_bmi_category_01.py",
                    "publictest_bmi_category_02.py",
                    "publictest_bmi_category_03.py",
                    "publictest_b.py",
                ])

        }
    }

    /// A family that the authored list leaves out is still saved: its guard
    /// and cases go after every authored item, so no generated test is lost.
    @Test func apply_familyMissingFromAuthoredItemsIsAppendedAtTheEnd() async throws {
        try await withPatternFamilyFixture { fixture in
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_a.py", content: "passed('a')\n"
            )
            let a = AuthoredRawScript(
                script: "publictest_a.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [pfBMIFamily()],
                authoredItems: [.script(a)],
                on: fixture.app.db
            )
            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(
                props.testSuites.map(\.script) == [
                    "publictest_a.py",
                    "publictest_bmi_category_exists.py",
                    "publictest_bmi_category_01.py",
                    "publictest_bmi_category_02.py",
                    "publictest_bmi_category_03.py",
                ])
            #expect(props.testSuites.dropFirst().allSatisfy { $0.generatedBy == "bmi_category" })
        }
    }

    /// Regression guard for the v0.4.95 "family results render at the end
    /// instead of in-line" bug.  Before the fix, `topologicallySorted` was
    /// a FIFO Kahn that let trailing no-dep scripts "cut in line" ahead of
    /// a family that the author had positioned *right* after its prereq —
    /// because the family's generated entries re-enter the queue AFTER
    /// every no-dep node already in it.  With authored-position priority,
    /// the family stays next to its prerequisite, matching what the
    /// instructor saw in the suite editor.
    @Test func apply_familyWithDependencyStaysInlineAfterPrereq() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_prereq.py", content: "passed('prereq')\n"
            )
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_tail.py", content: "passed('tail')\n"
            )
            let prereq = AuthoredRawScript(
                script: "publictest_prereq.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            let tail = AuthoredRawScript(
                script: "publictest_tail.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            let familyWithDep = PatternFamily(
                id: "bmi_category", name: "BMI Category Boundaries",
                kind: .boundaryEquality, functionName: "bmi_category",
                paramNames: ["bmi"],
                defaults: PatternDefaults(hint: "values below 18.5 should be 'underweight'"),
                cases: pfBMIFamily().cases,
                dependsOn: ["publictest_prereq.py"]
            )

            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [familyWithDep],
                authoredItems: [
                    .script(prereq),
                    .family(id: familyWithDep.id, sectionID: nil),
                    .script(tail),
                ],
                on: fixture.app.db
            )

            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(
                props.testSuites.map(\.script) == [
                    "publictest_prereq.py",
                    // prereq → guard → cases: the guard sits between the
                    // family's prerequisite and its cases.
                    "publictest_bmi_category_exists.py",
                    "publictest_bmi_category_01.py",
                    "publictest_bmi_category_02.py",
                    "publictest_bmi_category_03.py",
                    "publictest_tail.py",
                ], "Family-with-dep must render in-line with its prerequisite, not pushed to the end of the suite.")

        }
    }

    /// The `PUT /families` path invokes `applyPatternFamilies` with
    /// `authoredItems == nil` (the legacy branch).  When the family
    /// already has generated entries in the existing manifest, the legacy
    /// branch must keep the family anchored at its first-generated-entry
    /// position and must NOT dump it at the end of the suite.  Regression
    /// guard for v0.4.81's position-preservation fix and for the "family
    /// gets pushed to bottom when I edit its cases" user-reported bug.
    @Test func apply_editingExistingFamilyPreservesMiddlePosition() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_a.py", content: "passed('a')\n"
            )
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_b.py", content: "passed('b')\n"
            )
            let a = AuthoredRawScript(
                script: "publictest_a.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            let b = AuthoredRawScript(
                script: "publictest_b.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            // Seed: publish with family in the middle via explicit authoredItems.
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [pfBMIFamily()],
                authoredItems: [.script(a), .family(id: "bmi_category", sectionID: nil), .script(b)],
                on: fixture.app.db
            )

            // Now simulate `PUT /families` editing the family: mutate case 02
            // to have a different expected value and re-apply *without*
            // authoredItems (that's how the family-editor modal save wires up).
            var edited = pfBMIFamily().cases
            edited[1] = PatternCase(
                key: edited[1].key, label: edited[1].label,
                args: edited[1].args, expected: .string("normal (edited)")
            )
            let editedFamily = PatternFamily(
                id: "bmi_category", name: "BMI Category Boundaries",
                kind: .boundaryEquality, functionName: "bmi_category",
                paramNames: ["bmi"],
                defaults: PatternDefaults(
                    tier: .pub, points: 1,
                    hint: "values below 18.5 should be 'underweight'"),
                cases: edited
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [editedFamily],
                authoredItems: nil,
                on: fixture.app.db
            )

            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(
                props.testSuites.map(\.script) == [
                    "publictest_a.py",
                    "publictest_bmi_category_exists.py",
                    "publictest_bmi_category_01.py",
                    "publictest_bmi_category_02.py",
                    "publictest_bmi_category_03.py",
                    "publictest_b.py",
                ],
                "Editing a family's cases via the PUT /families legacy path must keep the family at its original middle position — not push it to the end of the suite."
            )

        }
    }

    /// The Create-page publish flow (`saveNewAssignment`) rebuilds the
    /// manifest from the form's raw-script list (no generated entries)
    /// and then re-runs `applyPatternFamilies` to regenerate them.
    /// Without passing `authoredItems`, the legacy branch sees no
    /// generatedBy markers and dumps every family at the end of the
    /// suite — which cascades into the submission view showing every
    /// family's test outcomes at the bottom.  This exercise the helper
    /// that reconstructs authoredItems from the draft's original
    /// manifest so family positions survive publish.
    @Test func apply_createPublishPreservesFamilyPosition() async throws {
        try await withPatternFamilyFixture { fixture in

            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_a.py", content: "passed('a')\n"
            )
            try await updateScriptInZip(
                zipPath: fixture.setup.zipPath,
                filename: "publictest_b.py", content: "passed('b')\n"
            )
            let a = AuthoredRawScript(
                script: "publictest_a.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            let b = AuthoredRawScript(
                script: "publictest_b.py", tier: .pub, points: 1,
                displayName: nil, dependsOn: []
            )
            // Draft state: family positioned in the middle.
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: [pfBMIFamily()],
                authoredItems: [.script(a), .family(id: "bmi_category", sectionID: nil), .script(b)],
                on: fixture.app.db
            )
            let draftProps = try pfDecodeManifest(fixture.setup.manifest)

            // Simulate `saveNewAssignment`'s manifest rebuild: strip
            // generated entries, keep raw entries only.
            let newRawEntries: [ConfiguredSuiteEntry] = [
                ConfiguredSuiteEntry(
                    script: "publictest_a.py", tier: "public",
                    order: 1, dependsOn: [], points: 1, displayName: nil),
                ConfiguredSuiteEntry(
                    script: "publictest_b.py", tier: "public",
                    order: 2, dependsOn: [], points: 1, displayName: nil),
            ]
            fixture.setup.manifest = try makeWorkerManifestJSON(
                testSuites: newRawEntries, includeMakefile: false,
                patternFamilies: draftProps.patternFamilies,
                // Threaded exactly as `saveNewAssignment` now does: the publish
                // rebuild used to drop the declaration on the floor.
                language: draftProps.language,
                languageDeclared: draftProps.languageDeclared == true
            )
            try await fixture.setup.save(on: fixture.app.db)

            // Re-apply with authoredItems reconstructed from the draft
            // manifest — this is the publish-path fix.
            let authored = authoredSuiteItemsFromDraftManifest(
                draftProps: draftProps,
                newRawEntries: newRawEntries
            )
            _ = try await applyPatternFamilies(
                to: fixture.setup,
                nextFamilies: draftProps.patternFamilies,
                authoredItems: authored,
                on: fixture.app.db
            )

            let props = try pfDecodeManifest(fixture.setup.manifest)
            #expect(
                props.testSuites.map(\.script) == [
                    "publictest_a.py",
                    "publictest_bmi_category_exists.py",
                    "publictest_bmi_category_01.py",
                    "publictest_bmi_category_02.py",
                    "publictest_bmi_category_03.py",
                    "publictest_b.py",
                ],
                "Create-publish must preserve the draft's family position; otherwise every published family ends up at the bottom."
            )

        }
    }

}
