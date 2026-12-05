// Tests/APITests/Languages/JavaSourceHelpersTests.swift
//
// The Java identifier rule and the generated class name. Both test one
// character against ASCII ranges (`a`...`z`, `A`...`Z`, `0`...`9`). The
// authoring suites pass ordinary names only, so a mutation run (2026-12-05)
// found that a range could be widened (`>= "a" || <= "z"` accepts every
// character) or cut to one end (`<= "0"`) and no test failed. These tests use
// the character just outside each end of each range: `` ` `` and `{` around
// the lower case, `@` and `[` around the upper case, `/` and `:` around the
// digits.

import Testing

@testable import APIServer

@Suite struct JavaSourceHelpersTests {

    // MARK: - isValidJavaIdentifier

    @Test func everyLetterDigitAndUnderscoreIsAccepted() {
        #expect(isValidJavaIdentifier("azAZ_09"))
        #expect(isValidJavaIdentifier("_tally"))
        #expect(isValidJavaIdentifier("Zeta"))
        #expect(isValidJavaIdentifier("count0"))
        #expect(isValidJavaIdentifier("count5"))
        #expect(isValidJavaIdentifier("count9"))
    }

    @Test(arguments: ["`a", "{a", "@a", "[a", "1a", "a`", "a{", "a@", "a[", "a/", "a:", "a-b", "a$"])
    func aCharacterOutsideTheRangesIsRefused(name: String) {
        #expect(!isValidJavaIdentifier(name))
    }

    // MARK: - javaGeneratedClassName

    @Test func theClassNameKeepsLettersAndDigitsAndReplacesTheRest() {
        #expect(javaGeneratedClassName(forStem: "publictest_bmi_01") == "CkTest_publictest_bmi_01")
        #expect(javaGeneratedClassName(forStem: "azAZ09") == "CkTest_azAZ09")
        #expect(javaGeneratedClassName(forStem: "`{@[/:") == "CkTest_______")
        #expect(javaGeneratedClassName(forStem: "bmi-01.x") == "CkTest_bmi_01_x")
    }
}
