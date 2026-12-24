// Tests/APITests/Infrastructure/JSONColumnTests.swift

import Testing

@testable import APIServer

@Suite struct JSONColumnTests {
    @Test func encodesWithSortedKeysAndRoundTrips() {
        let encoded = JSONColumn.encode(["b": 2, "a": 1])
        #expect(encoded == #"{"a":1,"b":2}"#)
        #expect(JSONColumn.decode(encoded, defaultValue: [String: Int]()) == ["a": 1, "b": 2])
    }

    @Test func undecodableTextYieldsTheDefault() {
        #expect(JSONColumn.decode("not json", defaultValue: ["fallback"]) == ["fallback"])
        #expect(JSONColumn.decode("", defaultValue: 7) == 7)
    }

    private struct DeclaredOutOfOrder: Codable, Equatable {
        let zeta: Int
        let alpha: Int
    }

    /// A synthesized `Codable` type writes its keys in declaration order, so
    /// only the sorted-keys setting puts `alpha` first. Equal values must give
    /// equal stored text.
    @Test func sortsTheKeysOfATypeThatDeclaresThemOutOfOrder() throws {
        let encoded = JSONColumn.encode(DeclaredOutOfOrder(zeta: 1, alpha: 2))
        #expect(encoded == #"{"alpha":2,"zeta":1}"#)
        let decoded = JSONColumn.decode(encoded, defaultValue: DeclaredOutOfOrder(zeta: 0, alpha: 0))
        #expect(decoded == DeclaredOutOfOrder(zeta: 1, alpha: 2))
    }

    /// The stored text is UTF-8: a name outside ASCII is kept as it is, not
    /// replaced by the fallback, and it reads back.
    @Test func textOutsideASCIIIsStoredAsUTF8AndReadsBack() {
        let encoded = JSONColumn.encode(["Café", "Zürich"])
        #expect(encoded == #"["Café","Zürich"]"#)
        #expect(JSONColumn.decode(encoded, defaultValue: [String]()) == ["Café", "Zürich"])
        #expect(JSONColumn.decode(#"["Montréal"]"#, defaultValue: ["fallback"]) == ["Montréal"])
    }

    /// The stored text keeps the encoder's other defaults: compact, with a
    /// slash escaped. A change here changes the text stored for equal values.
    @Test func theStoredTextIsCompactAndEscapesSlashes() {
        #expect(JSONColumn.encode(["a/b": [1, 2]]) == #"{"a\/b":[1,2]}"#)
    }

    /// A value that `JSONEncoder` refuses (a NaN) is stored as an empty JSON
    /// array, which still decodes.
    @Test func aValueThatDoesNotEncodeIsStoredAsAnEmptyArray() {
        let encoded = JSONColumn.encode([Double.nan])
        #expect(encoded == "[]")
        #expect(JSONColumn.decode(encoded, defaultValue: [1.0]) == [Double]())
    }
}
