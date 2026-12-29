// Tests/APITests/Assignments/AssignmentRequirementSpecTests.swift
//
// `assignmentRequirementSpec` turns the four runner-requirement fields of the
// assignment form into a spec, or nil when every field is blank. A nil spec
// means "any runner". No test called it, so a mutation run (2026-12-05) found
// seven survivors: a blank platform or architecture stored as "" in place of
// nil, an all-blank form that gave a spec, and a form with only one field
// filled in that gave nil. Each case below fills in exactly one field, so each
// `||` of the "is anything required" check has a case that only it decides.

import Core
import Testing

@testable import APIServer

@Suite struct AssignmentRequirementSpecTests {

    @Test func anAllBlankFormRequiresNothing() {
        #expect(
            assignmentRequirementSpec(platform: " ", architecture: "", languagesCSV: " , ", capabilitiesCSV: "")
                == nil)
    }

    @Test func aPlatformAloneIsARequirement() throws {
        let spec = try #require(
            assignmentRequirementSpec(platform: " Linux ", architecture: " ", languagesCSV: "", capabilitiesCSV: ""))
        #expect(spec.requiredPlatform == "linux")
        #expect(spec.requiredArchitecture == nil)
    }

    @Test func anArchitectureAloneIsARequirement() throws {
        let spec = try #require(
            assignmentRequirementSpec(platform: "", architecture: "ARM64", languagesCSV: "", capabilitiesCSV: ""))
        #expect(spec.requiredPlatform == nil)
        #expect(spec.requiredArchitecture == "arm64")
    }

    @Test func aLanguageAloneIsARequirement() throws {
        let spec = try #require(
            assignmentRequirementSpec(platform: "", architecture: "", languagesCSV: "Python, ", capabilitiesCSV: ""))
        #expect(spec.requiredLanguages == [AssignmentLanguageRequirement(language: "python")])
        #expect(spec.requiredCapabilities.isEmpty)
    }

    @Test func aCapabilityAloneIsARequirement() throws {
        let spec = try #require(
            assignmentRequirementSpec(platform: "", architecture: "", languagesCSV: "", capabilitiesCSV: "numpy"))
        #expect(spec.requiredCapabilities == [RunnerCapability(name: "numpy")])
        #expect(spec.requiredLanguages.isEmpty)
    }
}
