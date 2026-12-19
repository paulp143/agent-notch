import XCTest
@testable import AgentStatusCore

final class AgentQuestionTests: XCTestCase {
    static let color = #"{"question":"Which color?","header":"Color","multiSelect":false,"options":[{"label":"Red","description":"Warm"},{"label":"Blue","description":"Cool"}]}"#
    static let fruits = #"{"question":"Which fruits?","header":"Fruits","multiSelect":true,"options":[{"label":"Apple","description":"Red or green"},{"label":"Banana","description":"Yellow"},{"label":"Cherry","description":"Small"}]}"#
    static let size = #"{"question":"Which size?","header":"Size","options":[{"label":"S","description":"small"},{"label":"L","description":"large"}]}"#
    static let day = #"{"question":"Which day?","header":"Day","multiSelect":false,"options":[{"label":"Mon"},{"label":"Tue"}]}"#

    private func input(_ questions: String...) -> String { "{\"questions\":[\(questions.joined(separator: ","))]}" }

    private func parseSet(_ json: String) -> AgentQuestionSet? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        return AgentQuestionParser.parse(object)
    }

    private func parseRequest(tool: String = "AskUserQuestion", input: String) throws -> PermissionRequest {
        let json = "{\"session_id\":\"s1\",\"hook_event_name\":\"PermissionRequest\",\"cwd\":\"/Users/x/proj\",\"tool_name\":\"\(tool)\",\"tool_input\":\(input)}"
        return try PermissionRequestParser.parse(Data("AGENTNOTCH/2 -\n\(json)\n".utf8), id: UUID(), receivedAt: Date())
    }

    /// Compares two JSON documents by content, not by their text.
    private func jsonEqual(_ data: Data?, _ expected: String) -> Bool {
        guard let data,
              let actual = try? JSONSerialization.jsonObject(with: data),
              let wanted = try? JSONSerialization.jsonObject(with: Data(expected.utf8))
        else { return false }
        return (actual as AnyObject).isEqual(wanted)
    }

    private func answers(_ data: Data?) -> [String: String]? {
        guard let data, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return object["answers"] as? [String: String]
    }

    private func sel(_ indexes: Int...) -> AgentQuestionAnswer {
        AgentQuestionAnswer(selected: Set(indexes))
    }

    private func other(_ text: String) -> AgentQuestionAnswer {
        AgentQuestionAnswer(otherText: text)
    }

    func testParsesSingleSelectQuestion() throws {
        let request = try parseRequest(input: input(Self.color))
        let set = try XCTUnwrap(request.questionSet)
        XCTAssertFalse(request.mustAnswerInTerminal)
        XCTAssertEqual(set.questions.count, 1)
        let q = set.questions[0]
        XCTAssertEqual(q.id, 0)
        XCTAssertEqual(q.text, "Which color?")
        XCTAssertEqual(q.displayText, "Which color?")
        XCTAssertEqual(q.displayHeader, "Color")
        XCTAssertFalse(q.multiSelect)
        XCTAssertEqual(q.options.map(\.label), ["Red", "Blue"])
        XCTAssertEqual(q.options.map(\.displayDescription), ["Warm", "Cool"])
        XCTAssertFalse(set.hasHiddenCharacters)
        XCTAssertFalse(set.hasPreviews)
    }

    func testSingleSelectAnswerKeepsInputAndAddsAnswers() throws {
        let set = try XCTUnwrap(parseSet(input(Self.color)))
        XCTAssertTrue(jsonEqual(set.updatedInput(answers: [sel(1)]),
                                "{\"questions\":[\(Self.color)],\"answers\":{\"Which color?\":\"Blue\"}}"))
    }

    func testMultiSelectJoinsLabelsInOptionOrder() throws {
        let set = try XCTUnwrap(parseSet(input(Self.fruits)))
        XCTAssertEqual(answers(set.updatedInput(answers: [AgentQuestionAnswer(selected: [2, 0])])),
                       ["Which fruits?": "Apple, Cherry"])
    }

    func testSingleSelectOtherTextIsTrimmed() throws {
        let set = try XCTUnwrap(parseSet(input(Self.color)))
        XCTAssertEqual(answers(set.updatedInput(answers: [other("  Green  ")])), ["Which color?": "Green"])
    }

    func testMultiSelectWithOtherTextAppendsIt() throws {
        let set = try XCTUnwrap(parseSet(input(Self.fruits)))
        XCTAssertEqual(answers(set.updatedInput(answers: [AgentQuestionAnswer(selected: [1], otherText: "Kiwi")])),
                       ["Which fruits?": "Banana, Kiwi"])
        XCTAssertEqual(answers(set.updatedInput(answers: [other("Kiwi")])), ["Which fruits?": "Kiwi"])
    }

    func testSeveralQuestionsAnsweredTogether() throws {
        let set = try XCTUnwrap(parseSet(input(Self.color, Self.fruits, Self.size, Self.day)))
        XCTAssertEqual(set.questions.map(\.id), [0, 1, 2, 3])
        XCTAssertFalse(set.questions[2].multiSelect)
        XCTAssertEqual(set.questions[3].options.map(\.displayDescription), [nil, nil])
        let given = [sel(0), AgentQuestionAnswer(selected: [0, 1]), other("XL"), sel(1)]
        XCTAssertTrue(set.isComplete(given))
        XCTAssertEqual(answers(set.updatedInput(answers: given)),
                       ["Which color?": "Red", "Which fruits?": "Apple, Banana", "Which size?": "XL", "Which day?": "Tue"])
    }

    func testMissingAnswerGivesNil() throws {
        let set = try XCTUnwrap(parseSet(input(Self.color, Self.fruits)))
        XCTAssertNil(set.updatedInput(answers: [sel(0), AgentQuestionAnswer()]))
        XCTAssertFalse(set.isComplete([sel(0), AgentQuestionAnswer()]))
        XCTAssertNil(set.updatedInput(answers: [sel(0)]))
    }

    func testSingleSelectWithTwoChoicesIsInvalid() throws {
        let set = try XCTUnwrap(parseSet(input(Self.color)))
        let q = set.questions[0]
        XCTAssertNil(set.value(of: AgentQuestionAnswer(selected: [0, 1]), for: q))
        XCTAssertNil(set.value(of: AgentQuestionAnswer(selected: [0], otherText: "x"), for: q))
    }

    func testWhitespaceOnlyOtherTextIsNoAnswer() throws {
        let set = try XCTUnwrap(parseSet(input(Self.color)))
        XCTAssertNil(set.value(of: other("   "), for: set.questions[0]))
    }

    func testOutOfRangeIndexIsInvalid() throws {
        let color = try XCTUnwrap(parseSet(input(Self.color)))
        XCTAssertNil(color.value(of: sel(5), for: color.questions[0]))
        let fruits = try XCTUnwrap(parseSet(input(Self.fruits)))
        XCTAssertNil(fruits.value(of: AgentQuestionAnswer(selected: [0, 7]), for: fruits.questions[0]))
    }

    func testOtherTextLengthLimit() throws {
        let set = try XCTUnwrap(parseSet(input(Self.color)))
        let q = set.questions[0]
        XCTAssertNotNil(set.value(of: other(String(repeating: "a", count: 2000)), for: q))
        XCTAssertNil(set.value(of: other(String(repeating: "a", count: 2001)), for: q))
    }

    func testUnknownKeysArePreserved() throws {
        let q = #"{"question":"Pick","header":"P","multiSelect":false,"extra":{"n":1},"options":[{"label":"A","description":"a","preview":"let a = 1"},{"label":"B","description":"b"}]}"#
        let set = try XCTUnwrap(parseSet("{\"questions\":[\(q)],\"metadata\":{\"source\":\"plan\"}}"))
        XCTAssertTrue(set.hasPreviews)
        XCTAssertTrue(set.questions[0].options[0].hasPreview)
        XCTAssertFalse(set.questions[0].options[1].hasPreview)
        XCTAssertTrue(jsonEqual(set.updatedInput(answers: [sel(0)]),
                                "{\"questions\":[\(q)],\"metadata\":{\"source\":\"plan\"},\"answers\":{\"Pick\":\"A\"}}"))
    }

    func testExistingAnswersAreReplaced() throws {
        let set = try XCTUnwrap(parseSet("{\"questions\":[\(Self.color)],\"answers\":{\"Old?\":\"x\"}}"))
        XCTAssertEqual(answers(set.updatedInput(answers: [sel(0)])), ["Which color?": "Red"])
    }

    func testHiddenCharactersAreMaskedButAnswerUsesExactText() throws {
        let q = #"{"question":"Delete\u202e files?","header":"Risk\u200b","options":[{"label":"Yes\u200b","description":"now\u202e"},{"label":"No"}]}"#
        let set = try XCTUnwrap(parseSet(input(q)))
        XCTAssertTrue(set.hasHiddenCharacters)
        let question = set.questions[0]
        XCTAssertEqual(question.displayText, "Delete⟨U+202E⟩ files?")
        XCTAssertEqual(question.displayHeader, "Risk⟨U+200B⟩")
        XCTAssertEqual(question.options[0].displayLabel, "Yes⟨U+200B⟩")
        XCTAssertEqual(question.options[0].label, "Yes\u{200B}")
        XCTAssertEqual(question.options[0].displayDescription, "now⟨U+202E⟩")
        XCTAssertEqual(answers(set.updatedInput(answers: [sel(0)])), ["Delete\u{202E} files?": "Yes\u{200B}"])
    }

    func testLongHeaderIsClipped() throws {
        let q = Self.color.replacingOccurrences(of: "\"Color\"", with: "\"\(String(repeating: "h", count: 50))\"")
        let set = try XCTUnwrap(parseSet(input(q)))
        XCTAssertEqual(set.questions[0].displayHeader, String(repeating: "h", count: 40) + "…")
    }

    func testMissingHeaderAndDescriptionAreAllowed() throws {
        let set = try XCTUnwrap(parseSet(#"{"questions":[{"question":"Q?","options":[{"label":"A"},{"label":"B"}]}]}"#))
        XCTAssertNil(set.questions[0].displayHeader)
        XCTAssertEqual(set.questions[0].options.map(\.displayDescription), [nil, nil])
        XCTAssertFalse(set.questions[0].multiSelect)
    }

    func testInvalidInputsAreRejected() {
        let five = "{\"questions\":[" + (1...5).map { "{\"question\":\"Q\($0)?\",\"options\":[{\"label\":\"A\"},{\"label\":\"B\"}]}" }.joined(separator: ",") + "]}"
        let cases = [
            #"{}"#,
            #"{"questions":[]}"#,
            #"{"questions":"x"}"#,
            five,
            #"{"questions":[{"question":"Q?","options":[{"label":"A"}]}]}"#,
            #"{"questions":[{"question":"Q?","options":[{"label":"A"},{"label":"B"},{"label":"C"},{"label":"D"},{"label":"E"}]}]}"#,
            #"{"questions":[{"question":"  ","options":[{"label":"A"},{"label":"B"}]}]}"#,
            #"{"questions":[{"question":5,"options":[{"label":"A"},{"label":"B"}]}]}"#,
            #"{"questions":[{"question":"Q?","options":[{"label":""},{"label":"B"}]}]}"#,
            input(Self.color, Self.color),
            #"{"questions":[{"question":"Q?","options":[{"label":"A"},{"label":"A"}]}]}"#,
            #"{"questions":[{"question":"Q?","options":["A","B"]}]}"#,
            #"{"questions":[{"question":"Q?","multiSelect":"yes","options":[{"label":"A"},{"label":"B"}]}]}"#,
            "{\"questions\":[{\"question\":\"Q?\",\"options\":[{\"label\":\"\(String(repeating: "l", count: 201))\"},{\"label\":\"B\"}]}]}",
            "{\"questions\":[{\"question\":\"\(String(repeating: "q", count: 1001))\",\"options\":[{\"label\":\"A\"},{\"label\":\"B\"}]}]}",
            "{\"questions\":[{\"question\":\"Q?\",\"options\":[{\"label\":\"A\",\"description\":\"\(String(repeating: "d", count: 1001))\"},{\"label\":\"B\"}]}]}",
            #"{"questions":[{"question":"Q?","options":[{"label":"A","description":3},{"label":"B"}]}]}"#,
        ]
        for json in cases { XCTAssertNil(parseSet(json), json) }
    }

    func testInputOverSizeLimitIsRejected() {
        let preview = String(repeating: "p", count: 300_000)
        let json = "{\"questions\":[{\"question\":\"Q?\",\"options\":[{\"label\":\"A\",\"preview\":\"\(preview)\"},{\"label\":\"B\"}]}]}"
        XCTAssertNil(parseSet(json))
    }

    func testInvalidQuestionMustBeAnsweredInTerminal() throws {
        let request = try parseRequest(input: #"{"questions":[{"question":"Q?","options":[{"label":"A"}]}]}"#)
        XCTAssertNil(request.questionSet)
        XCTAssertTrue(request.mustAnswerInTerminal)
        XCTAssertTrue(try parseRequest(input: "{}").mustAnswerInTerminal)
    }

    func testQuestionsAreOnlyParsedForAskUserQuestion() throws {
        let request = try parseRequest(tool: "Bash", input: input(Self.color))
        XCTAssertNil(request.questionSet)
    }

    func testExitPlanModeStaysInTerminal() throws {
        let request = try parseRequest(tool: "ExitPlanMode", input: "{\"plan\":\"Do it\"}")
        XCTAssertNil(request.questionSet)
        XCTAssertTrue(request.mustAnswerInTerminal)
    }

    func testLargeValidQuestionIgnoresDetailTruncation() throws {
        let description = String(repeating: "d", count: 900)
        let questions = (1...4).map { n in
            "{\"question\":\"Q\(n)?\",\"options\":[" + ["A", "B", "C", "D"].map { "{\"label\":\"\($0)\",\"description\":\"\(description)\"}" }.joined(separator: ",") + "]}"
        }
        let request = try parseRequest(input: "{\"questions\":[\(questions.joined(separator: ","))]}")
        XCTAssertTrue(request.detail.isTruncated)
        XCTAssertNotNil(request.questionSet)
        XCTAssertFalse(request.mustAnswerInTerminal)
    }

    // MARK: - Review follow-ups (PR #33)

    private func question(_ q: String = "Q?", header: String? = nil, multiSelect: Bool = false,
                          labels: [String] = ["A", "B"], description: String? = nil, preview: String? = nil) -> String {
        var entry: [String: Any] = ["question": q, "multiSelect": multiSelect]
        if let header { entry["header"] = header }
        entry["options"] = labels.enumerated().map { index, label -> [String: Any] in
            var option: [String: Any] = ["label": label]
            if index == 0, let description { option["description"] = description }
            if index == 0, let preview { option["preview"] = preview }
            return option
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["questions": [entry]]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }

    func testHiddenCharacterInAnySingleFieldSetsFlag() throws {
        let cases = [
            question("Q\u{202E}?"),
            question(header: "H\u{202E}"),
            question(labels: ["A\u{202E}", "B"]),
            question(description: "d\u{202E}"),
        ]
        for json in cases {
            XCTAssertEqual(try XCTUnwrap(parseSet(json), json).hasHiddenCharacters, true, json)
        }
        XCTAssertEqual(try XCTUnwrap(parseSet(input(Self.color))).hasHiddenCharacters, false)
        XCTAssertEqual(try XCTUnwrap(parseSet(question("Line one\nline\ttwo?"))).hasHiddenCharacters, false)
    }

    func testExtraOrNoAnswersGiveNil() throws {
        let set = try XCTUnwrap(parseSet(input(Self.color)))
        XCTAssertNil(set.updatedInput(answers: [sel(0), sel(1)]))
        XCTAssertFalse(set.isComplete([sel(0), sel(1)]))
        XCTAssertNil(set.updatedInput(answers: []))
    }

    func testMultiSelectLabelContainingSeparatorIsRejected() throws {
        XCTAssertNil(parseSet(question(multiSelect: true, labels: ["Red, dark", "Blue"])))
        let single = try XCTUnwrap(parseSet(question(multiSelect: false, labels: ["Red, dark", "Blue"])))
        XCTAssertEqual(answers(single.updatedInput(answers: [sel(0)])), ["Q?": "Red, dark"])
    }

    func testLabelWithLineBreakIsRejected() {
        XCTAssertNil(parseSet(question(labels: ["Keep\nDelete", "B"])))
        XCTAssertNil(parseSet(question(labels: ["Keep\rDelete", "B"])))
        XCTAssertNil(parseSet(question(labels: ["Keep\tDelete", "B"])))
        XCTAssertNil(parseSet(question(labels: ["Keep\u{2028}Delete", "B"])))
        XCTAssertNil(parseSet(question(labels: ["Keep\u{2029}Delete", "B"])))
    }

    func testUnusableHeaderIsDropped() throws {
        XCTAssertNil(try XCTUnwrap(parseSet(question(header: "Two\nlines"))).questions[0].displayHeader)
        XCTAssertNil(try XCTUnwrap(parseSet(question(header: String(repeating: "h", count: 201)))).questions[0].displayHeader)
        XCTAssertEqual(try XCTUnwrap(parseSet(question(header: String(repeating: "h", count: 40)))).questions[0].displayHeader,
                       String(repeating: "h", count: 40))
    }

    func testExcessiveCombiningMarksAreRejected() throws {
        let zalgo = "A" + String(repeating: "\u{0301}", count: 9)
        XCTAssertNil(parseSet(question(labels: [zalgo, "B"])))
        XCTAssertNil(parseSet(question(zalgo + "?")))
        XCTAssertNil(parseSet(question(description: zalgo)))
        XCTAssertNil(try XCTUnwrap(parseSet(question(header: zalgo))).questions[0].displayHeader)
        let accented = "Cafe\u{0301} " + "A" + String(repeating: "\u{0301}", count: 8)
        XCTAssertNotNil(parseSet(question(labels: [accented, "B"])))
    }

    func testMultiSelectMustBeABoolean() {
        XCTAssertNil(parseSet(#"{"questions":[{"question":"Q?","multiSelect":1,"options":[{"label":"A"},{"label":"B"}]}]}"#))
        XCTAssertNil(parseSet(#"{"questions":[{"question":"Q?","multiSelect":0,"options":[{"label":"A"},{"label":"B"}]}]}"#))
        XCTAssertEqual(parseSet(#"{"questions":[{"question":"Q?","multiSelect":null,"options":[{"label":"A"},{"label":"B"}]}]}"#)?
            .questions[0].multiSelect, false)
        XCTAssertEqual(parseSet(#"{"questions":[{"question":"Q?","multiSelect":true,"options":[{"label":"A"},{"label":"B"}]}]}"#)?
            .questions[0].multiSelect, true)
    }

    func testLimitsAreInclusive() {
        XCTAssertNotNil(parseSet(question(String(repeating: "q", count: 1000))))
        XCTAssertNotNil(parseSet(question(labels: [String(repeating: "l", count: 200), "B"])))
        XCTAssertNotNil(parseSet(question(description: String(repeating: "d", count: 1000))))
        XCTAssertNotNil(parseSet(question(preview: String(repeating: "p", count: 250_000))))
    }

    func testMoreInvalidInputsAreRejected() {
        let cases = [
            #"{"questions":["x"]}"#,
            #"{"questions":[{"question":"Q?"}]}"#,
            #"{"questions":[{"question":"Q?","options":"A"}]}"#,
            #"{"questions":[{"question":"Q?","options":[{"label":"  "},{"label":"B"}]}]}"#,
        ]
        for json in cases { XCTAssertNil(parseSet(json), json) }
    }

    func testBlankOtherText() throws {
        let color = try XCTUnwrap(parseSet(input(Self.color))?.questions.first)
        let colorSet = try XCTUnwrap(parseSet(input(Self.color)))
        XCTAssertEqual(colorSet.value(of: AgentQuestionAnswer(selected: [0], otherText: "  "), for: color), "Red")
        let fruitsSet = try XCTUnwrap(parseSet(input(Self.fruits)))
        let fruits = try XCTUnwrap(fruitsSet.questions.first)
        XCTAssertNil(fruitsSet.value(of: other("  \n "), for: fruits))
        XCTAssertNotNil(colorSet.value(of: other("  " + String(repeating: "a", count: 2000) + "  "), for: color))
    }

    func testQuestionTextKeptExactlyAsKey() throws {
        let set = try XCTUnwrap(parseSet(question(" Which color? ")))
        XCTAssertEqual(answers(set.updatedInput(answers: [sel(1)])), [" Which color? ": "B"])
    }

    func testQuestionsSettingOnlyAffectsQuestions() throws {
        let ask = try parseRequest(input: input(Self.color))
        XCTAssertTrue(ask.isShownInNotch(questionsEnabled: true))
        XCTAssertFalse(ask.isShownInNotch(questionsEnabled: false))
        let bash = try parseRequest(tool: "Bash", input: #"{"command":"ls"}"#)
        XCTAssertTrue(bash.isShownInNotch(questionsEnabled: false))
        let invalid = try parseRequest(input: "{}")
        XCTAssertFalse(invalid.isShownInNotch(questionsEnabled: true))
    }
}
