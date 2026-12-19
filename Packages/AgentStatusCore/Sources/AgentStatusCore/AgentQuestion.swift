import Foundation

// Phase 4 (#15): answer Claude Code's AskUserQuestion in the notch.
// Decision (#16): hooks, not the Agent SDK. The existing PermissionRequest hook answers with
// behavior "allow" and updatedInput = the original tool_input plus "answers"
// (exact question text -> chosen label; multi-select labels joined with ", "; free text as typed).
// Invalid, oversized or unexpected input is never answered here: Claude Code asks in the terminal.

/// One choice of a question.
public struct AgentQuestionOption: Equatable, Sendable {
    /// Exact label from Claude Code. Sent back unchanged.
    public let label: String
    /// Label with hidden characters shown as ⟨U+XXXX⟩.
    public let displayLabel: String
    /// Masked description, nil when missing or blank.
    public let displayDescription: String?
    /// The option carries a preview; only the terminal shows it.
    public let hasPreview: Bool

    public init(label: String, displayLabel: String, displayDescription: String?, hasPreview: Bool) {
        self.label = label
        self.displayLabel = displayLabel
        self.displayDescription = displayDescription
        self.hasPreview = hasPreview
    }
}

/// One question of an AskUserQuestion call.
public struct AgentQuestion: Identifiable, Equatable, Sendable {
    /// Position in the call, starting at 0.
    public let id: Int
    /// Exact question text. Key in "answers".
    public let text: String
    /// Question text with hidden characters shown as ⟨U+XXXX⟩.
    public let displayText: String
    /// Short masked label such as "Auth method" (at most 40 characters + "…"), nil when missing.
    public let displayHeader: String?
    public let options: [AgentQuestionOption]
    public let multiSelect: Bool

    public init(id: Int, text: String, displayText: String, displayHeader: String?,
                options: [AgentQuestionOption], multiSelect: Bool) {
        self.id = id
        self.text = text
        self.displayText = displayText
        self.displayHeader = displayHeader
        self.options = options
        self.multiSelect = multiSelect
    }
}

/// What the user chose for one question.
public struct AgentQuestionAnswer: Equatable, Sendable {
    /// Indexes into `options`. Single select: at most one, and only without free text.
    public var selected: Set<Int>
    /// Free text ("Other"). Counts when it is not blank.
    public var otherText: String

    public init(selected: Set<Int> = [], otherText: String = "") {
        self.selected = selected
        self.otherText = otherText
    }
}

/// All questions of one AskUserQuestion call plus the input they came from.
public struct AgentQuestionSet: Equatable, Sendable {
    public let questions: [AgentQuestion]
    /// tool_input as received, as a JSON object (sorted keys). Base of updatedInput.
    public let originalInput: Data
    public let hasHiddenCharacters: Bool
    public let hasPreviews: Bool

    public init(questions: [AgentQuestion], originalInput: Data, hasHiddenCharacters: Bool, hasPreviews: Bool) {
        self.questions = questions
        self.originalInput = originalInput
        self.hasHiddenCharacters = hasHiddenCharacters
        self.hasPreviews = hasPreviews
    }

    /// The text sent for one question, or nil when the answer is missing or not valid.
    public func value(of answer: AgentQuestionAnswer, for question: AgentQuestion) -> String? {
        let other = answer.otherText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard other.count <= AgentQuestionParser.maxOtherCharacters,
              answer.selected.allSatisfy({ question.options.indices.contains($0) })
        else { return nil }
        let labels = answer.selected.sorted().map { question.options[$0].label }
        if question.multiSelect {
            let parts = other.isEmpty ? labels : labels + [other]
            return parts.isEmpty ? nil : parts.joined(separator: AgentQuestionParser.multiSelectSeparator)
        }
        if labels.count == 1 && other.isEmpty { return labels[0] }
        if labels.isEmpty && !other.isEmpty { return other }
        return nil
    }

    /// True when every question has a valid answer.
    public func isComplete(_ answers: [AgentQuestionAnswer]) -> Bool {
        guard answers.count == questions.count else { return false }
        return zip(questions, answers).allSatisfy { pair in value(of: pair.1, for: pair.0) != nil }
    }

    /// The original tool_input with "answers" set (an existing value is replaced).
    /// nil when any answer is missing or invalid.
    public func updatedInput(answers: [AgentQuestionAnswer]) -> Data? {
        guard answers.count == questions.count,
              var input = (try? JSONSerialization.jsonObject(with: originalInput)) as? [String: Any]
        else { return nil }
        var result: [String: String] = [:]
        for (question, answer) in zip(questions, answers) {
            guard let value = value(of: answer, for: question) else { return nil }
            result[question.text] = value
        }
        input["answers"] = result
        guard JSONSerialization.isValidJSONObject(input) else { return nil }
        return try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

public enum AgentQuestionParser {
    public static let toolName = "AskUserQuestion"
    public static let multiSelectSeparator = ", "
    public static let declineMessage = "The user declined to answer these questions in Agent Notch."
    public static let maxOtherCharacters = 2000
    static let questionCountRange = 1...4
    static let optionCountRange = 2...4
    static let maxQuestionCharacters = 1000
    static let maxHeaderCharacters = 40
    /// Longer headers are not shown at all (they are clipped to maxHeaderCharacters for display).
    static let maxHeaderInputCharacters = 200
    /// More combining marks on one character than this can draw over the buttons ("Zalgo").
    static let maxCombiningMarksPerCharacter = 8
    static let maxLabelCharacters = 200
    static let maxDescriptionCharacters = 1000
    static let maxInputBytes = 256 * 1024

    /// nil = the notch cannot answer this input; Claude Code asks in the terminal.
    public static func parse(_ input: [String: Any]) -> AgentQuestionSet? {
        guard let rawQuestions = input["questions"] as? [Any],
              questionCountRange.contains(rawQuestions.count),
              JSONSerialization.isValidJSONObject(input),
              let original = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]),
              original.count <= maxInputBytes
        else { return nil }
        var questions: [AgentQuestion] = []
        var texts = Set<String>()
        var hidden = false
        var previews = false
        for (index, raw) in rawQuestions.enumerated() {
            guard let entry = raw as? [String: Any],
                  let text = visibleText(entry["question"], limit: maxQuestionCharacters),
                  texts.insert(text).inserted,
                  let rawOptions = entry["options"] as? [Any],
                  optionCountRange.contains(rawOptions.count)
            else { return nil }
            var multiSelect = false
            if let flag = entry["multiSelect"], !(flag is NSNull) {
                // Only a real JSON boolean; NSNumber(1) would otherwise bridge to true.
                guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
                multiSelect = number.boolValue
            }
            var options: [AgentQuestionOption] = []
            var labels = Set<String>()
            for rawOption in rawOptions {
                guard let option = rawOption as? [String: Any],
                      let label = visibleText(option["label"], limit: maxLabelCharacters),
                      isSingleLine(label),
                      // "A, B" could not be told apart from choosing A and B.
                      !(multiSelect && label.contains(multiSelectSeparator)),
                      labels.insert(label).inserted
                else { return nil }
                var description: String?
                if let value = option["description"], !(value is NSNull) {
                    guard let text = value as? String, text.count <= maxDescriptionCharacters,
                          !hasExcessiveCombiningMarks(text)
                    else { return nil }
                    description = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
                }
                let hasPreview = (option["preview"] as? String).map { !$0.isEmpty } ?? false
                let maskedLabel = PermissionRequestParser.maskHiddenCharacters(label)
                let maskedDescription = description.map(PermissionRequestParser.maskHiddenCharacters)
                hidden = hidden || maskedLabel.changed || (maskedDescription?.changed ?? false)
                previews = previews || hasPreview
                options.append(AgentQuestionOption(label: label, displayLabel: maskedLabel.text,
                                                   displayDescription: maskedDescription?.text,
                                                   hasPreview: hasPreview))
            }
            let maskedText = PermissionRequestParser.maskHiddenCharacters(text)
            // An unusable header is dropped, not rejected: it is only a label above the question.
            let maskedHeader = visibleText(entry["header"], limit: maxHeaderInputCharacters)
                .flatMap { isSingleLine($0) ? $0 : nil }
                .map(PermissionRequestParser.maskHiddenCharacters)
            hidden = hidden || maskedText.changed || (maskedHeader?.changed ?? false)
            questions.append(AgentQuestion(
                id: index,
                text: text,
                displayText: maskedText.text,
                displayHeader: maskedHeader.map { PermissionRequestParser.clip($0.text, maxHeaderCharacters) },
                options: options,
                multiSelect: multiSelect
            ))
        }
        return AgentQuestionSet(questions: questions, originalInput: original,
                                hasHiddenCharacters: hidden, hasPreviews: previews)
    }

    /// A string with visible content within the limit, returned unchanged (answer keys must match exactly).
    static func visibleText(_ value: Any?, limit: Int) -> String? {
        guard let text = value as? String, text.count <= limit,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !hasExcessiveCombiningMarks(text)
        else { return nil }
        return text
    }

    /// Labels and headers must stay on one line, so one option cannot look like two.
    static func isSingleLine(_ text: String) -> Bool {
        !text.unicodeScalars.contains { scalar in
            scalar == "\n" || scalar == "\r" || scalar == "\t"
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
        }
    }

    /// True when a single character carries more than maxCombiningMarksPerCharacter marks.
    static func hasExcessiveCombiningMarks(_ text: String) -> Bool {
        text.contains { character in
            character.unicodeScalars.filter { scalar in
                let category = scalar.properties.generalCategory
                return category == .nonspacingMark || category == .enclosingMark
            }.count > maxCombiningMarksPerCharacter
        }
    }
}
