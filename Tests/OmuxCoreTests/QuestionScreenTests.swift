import XCTest
@testable import OmuxCore

/// Screens captured from Claude Code 2.1.319's question dialog.
final class QuestionScreenTests: XCTestCase {
    private let questions = [
        Question(text: "When Claude Code asks several questions at once, how should the transcript card present them?", header: "Layout",
                 options: ["All at once (Recommended)", "One at a time"], descriptions: ["Every question…", "The card shows…"], multi: false),
        Question(text: "Which other parts of the question dialog should the card handle?", header: "Features",
                 options: ["Multi-select questions", "Type my own answer", "Chat about this"], multi: true),
    ]

    private let singleSelect = """
    ⏺ Background command completed (exit code 0)
    ─────────────────────────────────────────────────
    ←  ☐ Layout  ☐ Features  ✔ Submit  →
    │ When Claude Code asks several questions at once, how should the transcript card present them?
    ❯ 1. All at once (Recommended)
         Every question in the card with its own buttons; the answers are sent together when the last one is picked.
      2. One at a time
         The card shows the current question and moves to the next after each pick, like the terminal.
      3. Type something.
    ─────────────────────────────────────────────────
      4. Chat about this
    Enter to select · Tab/Arrow keys to navigate · Esc to cancel
    """

    /// One question, as Claude Code draws it now: a chip in place of the tabs, no Submit.
    private let oneQuestion = """
      1. Page title. src/app/settings/page.tsx exports metadata with the title "Settings".
      2. h1 heading. The settings page renders an h1 "Settings" above the two h2 sections.
    ✻ Churned for 25s
    ❯ Use the AskUserQuestion tool now to ask me one question titled Colour with two options.
    ─────────────────────────────────────────────────
    □ Colour

    Which colour do you want?

    ❯ 1. Red
         Choose red
      2. Blue
         Choose blue
      3. Type something.
    ─────────────────────────────────────────────────
      4. Chat about this
    Enter to select · ↑/↓ to navigate · Esc to cancel
    """

    private let multiSelect = """
    ─────────────────────────────────────────────────
    ←  ☒ Layout  ☐ Features  ✔ Submit  →
    │ Which other parts of the question dialog should the card handle?
      1. [x] Multi-select questions
             Tick several options and confirm.
    ❯ 2. [ ] Type my own answer
             A text field for the 'Other' choice.
      3. [ ] Chat about this
             A button that rejects the questions.
      4. [ ] Type something
         Submit
    ─────────────────────────────────────────────────
      5. Chat about this
    Enter to select · ↑/↓ to navigate · Esc to cancel
    """

    private let review = """
    ─────────────────────────────────────────────────
    ←  ☒ Layout  ☒ Features  ✔ Submit  →
    Review your answers
     │ ● When Claude Code asks several questions at once, how should the transcript card present them?
       → One at a time
     ● Which other parts of the question dialog should the card handle?
       → Type my own answer
    Ready to submit your answers?
    ❯ 1. Submit answers
      2. Cancel
    """

    private func lines(_ screen: String) -> [String] { screen.components(separatedBy: "\n") }

    func testTheFirstQuestionWithItsRowsAndHighlight() throws {
        let dialog = try XCTUnwrap(QuestionScreen.parse(lines(singleSelect), questions: questions))
        XCTAssertEqual(dialog.page, .question(0))
        XCTAssertEqual(dialog.answered, [false, false])
        XCTAssertEqual(dialog.rows.map(\.kind), [.option(0), .option(1), .type, .chat])
        XCTAssertEqual(dialog.rows.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(dialog.cursor, 0)
        XCTAssertEqual(dialog.rows.compactMap(\.checked), [], "a single-select question has no boxes")
        XCTAssertEqual(QuestionScreen.keys(from: 0, to: 1), "\u{1b}[B")
        XCTAssertEqual(QuestionScreen.keys(from: 0, to: 3), "\u{1b}[B\u{1b}[B\u{1b}[B")
    }

    /// The option labelled like the dialog's own "Chat about this" row is still an option.
    func testAMultiSelectQuestionWithTicksAndItsSubmitRow() throws {
        let dialog = try XCTUnwrap(QuestionScreen.parse(lines(multiSelect), questions: questions))
        XCTAssertEqual(dialog.page, .question(1))
        XCTAssertEqual(dialog.answered, [true, false])
        XCTAssertEqual(dialog.rows.map(\.kind), [.option(0), .option(1), .option(2), .type, .submit, .chat])
        XCTAssertEqual(dialog.rows.map(\.checked), [true, false, false, false, nil, nil])
        XCTAssertEqual(dialog.rows.map(\.number), [1, 2, 3, 4, nil, 5])
        XCTAssertEqual(dialog.cursor, 1)
        XCTAssertEqual(QuestionScreen.keys(from: 1, to: 4), "\u{1b}[B\u{1b}[B\u{1b}[B")
        XCTAssertEqual(QuestionScreen.keys(from: 1, to: 0), "\u{1b}[A")
    }

    func testTheReviewPage() throws {
        let dialog = try XCTUnwrap(QuestionScreen.parse(lines(review), questions: questions))
        XCTAssertEqual(dialog.page, .review)
        XCTAssertEqual(dialog.rows.map(\.kind), [.submitAnswers, .cancel])
        XCTAssertEqual(dialog.cursor, 0)
        XCTAssertEqual(dialog.review.count, 2)
        XCTAssertTrue(dialog.review[0].hasSuffix("→ One at a time"))
        XCTAssertTrue(dialog.review[1].hasSuffix("→ Type my own answer"))
    }

    /// Captured with two questions pending: no │ before the question, [✔] for a tick, and the
    /// confirm row reads Next rather than Submit.
    func testAMultiSelectQuestionWithMoreToCome() throws {
        let screen = """
        ←  ☒ Symptom  ☐ View  ✔ Submit  →
        What goes wrong with the question card in omux? Pick everything you've seen.
        ❯ 1. [✔] No card at all
                 The question only shows in the terminal; the transcript shows nothing or a generic 'needs you' row.
          2. [ ] Wrong or stale content
                 The card shows a different question, the wrong options, or doesn't move on after an answer.
          3. [✔] Clicks don't land
                 A button does nothing, or picks the wrong row, or the review page never submits.
          4. [ ] Only the terminal view works
                 It works when the terminal is shown but not in the transcript view.
          5. [ ] Type something
             Next
        ─────────────────────────────────────────────────
          6. Chat about this
        Enter to select · Tab/Arrow keys to navigate · Esc to cancel
        """
        let asked = [
            Question(text: "What goes wrong with the question card in omux? Pick everything you've seen.", header: "Symptom",
                     options: ["No card at all", "Wrong or stale content", "Clicks don't land", "Only the terminal view works"], multi: true),
            Question(text: "Which view were you in when it went wrong?", header: "View", options: ["Transcript view", "Terminal view", "Both"], multi: false),
        ]
        let dialog = try XCTUnwrap(QuestionScreen.parse(lines(screen), questions: asked))
        XCTAssertEqual(dialog.page, .question(0))
        XCTAssertEqual(dialog.answered, [true, false])
        XCTAssertEqual(dialog.rows.map(\.kind), [.option(0), .option(1), .option(2), .option(3), .type, .submit, .chat])
        XCTAssertEqual(dialog.rows.map(\.checked), [true, false, true, false, false, nil, nil])
        XCTAssertEqual(dialog.rows[5].label, "Next")
        XCTAssertEqual(dialog.cursor, 0)
    }

    func testNoDialogWhenTheScreenShowsNone() {
        XCTAssertNil(QuestionScreen.parse(["❯ ", "  ~/omux  main"], questions: questions))
    }

    // Claude Code 2.1.353 uses an Ask heading and a compact review.
    func testCompactQuestionAndReview() throws {
        let asked = [
            Question(text: "Which theme?", header: "Theme", options: ["Indigo", "Mint"], multi: false),
            Question(text: "Tools?", header: "Tools", options: ["Board", "Canvas"], multi: true),
        ]
        let hint = "↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel"
        let first = [" Ask · Theme", "Which theme?", "❯ 1. Indigo", "  2. Mint", "  3. Type something else", hint]
        let one = try XCTUnwrap(QuestionScreen.parse(first, questions: [asked[0]]))
        XCTAssertEqual(one.rows.map(\.kind), [.option(0), .option(1), .type])
        XCTAssertEqual(one.cursor, 0)
        let other = [" Ask  Theme ✓  Tools   Submit", "Tools?", "  1. [✔] Board", "❯ 2. [ ] Canvas",
                     "  3. [ ] Type something else", "     Next", hint]
        let two = try XCTUnwrap(QuestionScreen.parse(other, questions: asked))
        XCTAssertEqual(two.page, .question(1))
        XCTAssertEqual(two.answered, [true, false])
        XCTAssertEqual(two.rows.map(\.checked), [true, false, false, nil])
        XCTAssertEqual(two.row(.submit), 3)
        let last = [" Ask Theme ✓ Tools ✓ Submit", "Theme: Mint", "Tools: Board, Canvas",
                    "❯ 1. Submit answers", "  2. Cancel", hint]
        let review = try XCTUnwrap(QuestionScreen.parse(last, questions: asked))
        XCTAssertEqual(review.page, .review)
        XCTAssertEqual(review.review, ["Theme → Mint", "Tools → Board, Canvas"])
        XCTAssertEqual(review.rows.map(\.kind), [.submitAnswers, .cancel])
        XCTAssertEqual(review.cursor, 0)
        XCTAssertFalse(QuestionScreen.enteringText(first))
        XCTAssertTrue(QuestionScreen.enteringText(["↑/↓ to navigate · enter to submit · esc to cancel"]))
        XCTAssertFalse(QuestionScreen.enteringText(["Press enter to submit"]))
        XCTAssertNil(QuestionScreen.parse(first.dropLast() + ["↑/↓ to navigate · enter to submit"], questions: asked))
        XCTAssertNil(QuestionScreen.parse([" Ask · Theme", "❯ 2. Mint", hint], questions: asked))
        XCTAssertNil(QuestionScreen.parse([" Ask · Theme", "❯ 1. Delete", " 2. Cancel", hint], questions: asked))
    }

    func testOneQuestionWithoutTabs() {
        let question = Question(text: "Which colour do you want?", header: "Colour", options: ["Red", "Blue"], descriptions: ["Choose red", "Choose blue"], multi: false)
        let dialog = QuestionScreen.parse(oneQuestion.components(separatedBy: "\n"), questions: [question])
        XCTAssertEqual(dialog?.page, .question(0))
        XCTAssertEqual(dialog?.rows.map(\.kind), [.option(0), .option(1), .type, .chat])
        XCTAssertEqual(dialog?.cursor, 0)
        XCTAssertEqual(dialog?.answered, [false])
    }

    /// Captured from Claude Code 2.1.358.
    func testReadsTheRewordedDialog() throws {
        func ask(multi: Bool) -> [Question] {
            [Question(text: "Which colour should the button be?", header: "Colour", options: ["Green", "Blue"],
                      descriptions: ["The one it has now", "The one on the site"], multi: multi)]
        }
        let one = """
        ❯ ask me
        ──────────────────────────────────
          Ask · Colour
          Which colour should the button be?
          ❯ 1. Green
               The one it has now
            2. Blue
               The one on the site
            3. Type something else
          ↑/↓ to navigate · enter to select · esc to cancel
        """.components(separatedBy: "\n")
        let single = try XCTUnwrap(QuestionScreen.parse(one, questions: ask(multi: false)))
        XCTAssertEqual(single.rows.map(\.kind), [.option(0), .option(1), .type])
        XCTAssertEqual(single.cursor, 0)

        let many = """
          Ask · Colour
          Which colour should the button be?
          ❯ 1. [ ] Green
                   The one it has now
            2. [ ] Blue
                   The one on the site
            3. [ ] Type something else
               Submit
          ↑/↓ to navigate · space to toggle · esc to cancel
        """.components(separatedBy: "\n")
        let multi = try XCTUnwrap(QuestionScreen.parse(many, questions: ask(multi: true)))
        XCTAssertEqual(multi.rows.map(\.kind), [.option(0), .option(1), .type, .submit])
        XCTAssertEqual(multi.rows.map(\.checked), [false, false, false, nil])
    }
}
