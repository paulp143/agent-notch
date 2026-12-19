//
//  AgentQuestionView.swift
//  boringNotch
//
//  Answer Claude Code's AskUserQuestion in the open notch (#17, #18).
//

import AgentStatusCore
import SwiftUI

struct AgentQuestionView: View {
    let request: PermissionRequest
    let questionSet: AgentQuestionSet
    let total: Int
    @ObservedObject var manager = AgentStatusManager.shared
    @State private var page = 0
    @State private var answers: [AgentQuestionAnswer]
    @State private var isArmed = false
    @State private var isEnteringOther = false
    /// After the first page change the guard is shorter: it only has to catch a double click on Next/Send.
    @State private var hasChangedPage = false
    @FocusState private var otherFocused: Bool

    init(request: PermissionRequest, questionSet: AgentQuestionSet, total: Int) {
        self.request = request
        self.questionSet = questionSet
        self.total = total
        _answers = State(initialValue: Array(repeating: AgentQuestionAnswer(), count: questionSet.questions.count))
    }

    private var questions: [AgentQuestion] { questionSet.questions }

    private var current: AgentQuestion? {
        questions.indices.contains(page) ? questions[page] : nil
    }

    private var currentAnswer: AgentQuestionAnswer {
        answers.indices.contains(page) ? answers[page] : AgentQuestionAnswer()
    }

    private var isLastPage: Bool { page >= questions.count - 1 }

    private var currentIsAnswered: Bool {
        guard let question = current else { return false }
        return questionSet.value(of: currentAnswer, for: question) != nil
    }

    private var hasOtherText: Bool {
        !currentAnswer.otherText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var title: String {
        questions.count > 1 ? "Question \(page + 1) of \(questions.count)" : "Question"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if let question = current {
                content(question)
            }
            buttonRow
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Restarts for every page, so a double click on Next cannot land on the next page or on Send.
        // A new request gets a new view identity (.id(request.id)) and starts with the full 0.6 s.
        .task(id: page) {
            isArmed = false
            try? await Task.sleep(nanoseconds: hasChangedPage ? 300_000_000 : 600_000_000)
            if !Task.isCancelled { isArmed = true }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "questionmark.bubble.fill")
                .foregroundStyle(.blue)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let chip = current?.displayHeader {
                Text(chip)
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.white.opacity(0.12)))
            }
            Text(request.projectName)
                .font(.caption)
                .foregroundStyle(.gray)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let question = current {
                Text(question.multiSelect ? "Choose one or more" : "Choose one")
                    .font(.caption2)
                    .foregroundStyle(.gray)
                    .lineLimit(1)
            }
            if total > 1 {
                Text("1 of \(total)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.gray)
            }
        }
        .clipped()
    }

    private func content(_ question: AgentQuestion) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 3) {
                if questionSet.hasHiddenCharacters {
                    Text("Contains hidden or control characters, shown as ⟨U+…⟩. Check carefully.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Text(question.displayText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Two columns: the open notch is wide but only about 190 pt high.
                LazyVGrid(columns: optionColumns, alignment: .leading, spacing: 3) {
                    ForEach(question.options.indices, id: \.self) { index in
                        optionRow(question, index: index)
                    }
                }
                otherRow(question)
                if questionSet.hasPreviews {
                    Text("Some options have a preview that only the terminal shows.")
                        .font(.caption2)
                        .foregroundStyle(.gray)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06)))
    }

    private let optionColumns = [
        GridItem(.flexible(), spacing: 8, alignment: .topLeading),
        GridItem(.flexible(), spacing: 8, alignment: .topLeading),
    ]

    private func optionRow(_ question: AgentQuestion, index: Int) -> some View {
        let option = question.options[index]
        let isOn = currentAnswer.selected.contains(index)
        let symbol: String
        if question.multiSelect {
            symbol = isOn ? "checkmark.square.fill" : "square"
        } else {
            symbol = isOn ? "largecircle.fill.circle" : "circle"
        }
        return Button {
            toggle(index, in: question)
        } label: {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(isOn ? Color.blue : Color.gray)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.displayLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = option.displayDescription {
                        // One line keeps all options visible; the full text is in the tooltip.
                        Text(description)
                            .font(.caption2)
                            .foregroundStyle(.gray)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(description)
                    }
                }
                Spacer(minLength: 0)
            }
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isArmed)
    }

    @ViewBuilder
    private func otherRow(_ question: AgentQuestion) -> some View {
        if isEnteringOther {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    TextField("Your answer", text: otherText)
                        .textFieldStyle(.roundedBorder)
                        .focused($otherFocused)
                        .onSubmit { advance() }
                        .onExitCommand { isEnteringOther = false }
                    Button("Done") { isEnteringOther = false }
                }
                Text("Claude receives this text. Never enter passwords or tokens.")
                    .font(.caption2)
                    .foregroundStyle(.gray)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .background(NotchKeyboardFocus())
            .onAppear {
                DispatchQueue.main.async { otherFocused = true }
            }
        } else {
            Button {
                startOther(question)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.pencil")
                        .foregroundStyle(hasOtherText ? Color.blue : Color.gray)
                    Text(hasOtherText ? "Other: " + currentAnswer.otherText : "Other…")
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isArmed)
        }
    }

    private var otherText: Binding<String> {
        Binding(
            get: { currentAnswer.otherText },
            set: { value in
                guard answers.indices.contains(page) else { return }
                answers[page].otherText = String(value.prefix(AgentQuestionParser.maxOtherCharacters))
                // Single select: typed text replaces the chosen option, but only once there is text.
                if current?.multiSelect == false,
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    answers[page].selected = []
                }
            }
        )
    }

    private var buttonRow: some View {
        HStack(spacing: 8) {
            Button("Terminal") { manager.answerInTerminal(request.id) }
                .help("Answer in the terminal instead")
            Button("Decline") { manager.decide(request.id, .deny(message: AgentQuestionParser.declineMessage)) }
                .help("Tell Claude you do not want to answer")
            Spacer(minLength: 4)
            if page > 0 {
                Button("Back") { goTo(page - 1) }
            }
            Button(isLastPage ? "Send" : "Next") { advance() }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(!currentIsAnswered || (isLastPage && !questionSet.isComplete(answers)))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!isArmed)
    }

    private func toggle(_ index: Int, in question: AgentQuestion) {
        guard answers.indices.contains(page) else { return }
        if question.multiSelect {
            if answers[page].selected.contains(index) {
                answers[page].selected.remove(index)
            } else {
                answers[page].selected.insert(index)
            }
        } else {
            answers[page].selected = [index]
            answers[page].otherText = ""
            isEnteringOther = false
        }
    }

    private func startOther(_ question: AgentQuestion) {
        guard answers.indices.contains(page) else { return }
        isEnteringOther = true
    }

    private func goTo(_ newPage: Int) {
        guard questions.indices.contains(newPage) else { return }
        isEnteringOther = false
        hasChangedPage = true
        isArmed = false
        page = newPage
    }

    private func advance() {
        guard isArmed, currentIsAnswered else { return }
        if isLastPage {
            guard questionSet.isComplete(answers) else { return }
            manager.answerQuestions(request.id, answers)
        } else {
            goTo(page + 1)
        }
    }
}
