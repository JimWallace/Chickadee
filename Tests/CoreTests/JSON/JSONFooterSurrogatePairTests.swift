// Tests/CoreTests/JSON/JSONFooterSurrogatePairTests.swift
//
// A `\u` escape for a character outside the Basic Multilingual Plane is a
// UTF-16 surrogate pair. Python's `json.dumps` writes every such character that
// way unless `ensure_ascii=False` is passed, so a test script that prints
// `json.dumps({"score": 0.5, "shortResult": "half done 🎉"})` emits
// `"half done \ud83c\udf89"`. The footer parser read each half on its own,
// found no scalar for a surrogate, and dropped the whole footer: the raw JSON
// became the shortResult and the `score` was lost.
//
// As in the sibling suites, `parseJSON` is internal to RunnerCore, so these
// tests drive it through the public `interpretScriptOutput`. "shortResult is
// the footer's value" proves the line parsed, and "shortResult is the raw
// line" proves it did not.

import Core
import Testing

@Suite struct JSONFooterSurrogatePairTests {

    private func interpret(stdout: String) -> InterpretedScriptResult {
        interpretScriptOutput(
            ScriptOutput(
                exitCode: 0, stdout: stdout, stderr: "", executionTimeMs: 0, timedOut: false))
    }

    @Test(arguments: [#"\ud83c\udf89"#, #"\uD83C\uDF89"#])
    func aSurrogatePairIsOneCharacter(_ escape: String) {
        let result = interpret(stdout: #"{"shortResult":"half done \#(escape)","score":0.5}"#)
        #expect(result.shortResult == "half done 🎉")
        #expect(result.score == 0.5)
    }

    @Test func theFirstAndLastNonBMPScalarsDecode() {
        #expect(interpret(stdout: #"{"shortResult":"\ud800\udc00"}"#).shortResult == "\u{10000}")
        #expect(interpret(stdout: #"{"shortResult":"\udbff\udfff"}"#).shortResult == "\u{10FFFF}")
    }

    /// A surrogate that is not half of a pair is not a character, so the line
    /// is still not a footer.
    @Test(arguments: [
        #"{"shortResult":"\ud83c","score":0.5}"#,
        #"{"shortResult":"\ud83cx","score":0.5}"#,
        #"{"shortResult":"\ud83c\u0041","score":0.5}"#,
        #"{"shortResult":"\ud83c\ud83c","score":0.5}"#,
        #"{"shortResult":"\udf89","score":0.5}"#,
        #"{"shortResult":"\ud83c\u"}"#,
    ])
    func aLoneSurrogateIsNotAFooter(_ line: String) {
        let result = interpret(stdout: line)
        #expect(result.shortResult == line)
        #expect(result.score == 1.0)
    }
}
