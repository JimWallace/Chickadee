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

    /// Eight keys, declared in reverse order. Without sorted keys the encoder
    /// writes them in an order that can change from one process to the next,
    /// so eight keys make an order that is sorted by chance very unlikely.
    private struct EightKeys: Codable, Equatable {
        let hotel: Int
        let golf: Int
        let foxtrot: Int
        let echo: Int
        let delta: Int
        let charlie: Int
        let bravo: Int
        let alpha: Int
    }

    /// Equal values must give equal stored text, so the keys are sorted.
    @Test func sortsTheKeysOfATypeThatDeclaresThemOutOfOrder() {
        let value = EightKeys(hotel: 8, golf: 7, foxtrot: 6, echo: 5, delta: 4, charlie: 3, bravo: 2, alpha: 1)
        let encoded = JSONColumn.encode(value)
        #expect(
            encoded
                == #"{"alpha":1,"bravo":2,"charlie":3,"delta":4,"echo":5,"foxtrot":6,"golf":7,"hotel":8}"#)
        let fallback = EightKeys(hotel: 0, golf: 0, foxtrot: 0, echo: 0, delta: 0, charlie: 0, bravo: 0, alpha: 0)
        #expect(JSONColumn.decode(encoded, defaultValue: fallback) == value)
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
