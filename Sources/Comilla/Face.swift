import AVFoundation
import Observation
import SwiftUI

/// The user reads sentences from the screen, so Comilla knows the words without a microphone.
/// The mouth crops stay in memory until learning ends. Only the learned weights go to disk.
@Observable
final class FaceLesson {
    enum Stage: Equatable {
        case intro, starting, reading, paused, learning, learned(before: Int, after: Int), problem(String)
    }
    enum Hint: String {
        case ready = "The next sentence comes when your lips stop."
        case reading = "Reading your lips…"
        case noFace = "Face the camera. Keep one face in view."
        case short = "That was too short. Read the whole sentence again."
        case long = "That was too long. Read it again without a break."
    }

    private(set) var stage = Stage.intro
    private(set) var hint = Hint.ready
    private(set) var preview: CGImage?
    private(set) var progress = 0.0
    private(set) var readings = [ModelFiles.Reading]()
    private var queue = sentences
    private var skipped = [String]()

    @ObservationIgnored private let files: ModelFiles
    @ObservationIgnored private let camera = Camera(side: MouthFrame.learningSide)
    @ObservationIgnored private var recording = FaceLesson.newRecording
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var lastFrame = ContinuousClock.now
    @ObservationIgnored private var lastFace = ContinuousClock.now
    @ObservationIgnored private var lastPreview = -Double.infinity
    @ObservationIgnored private var longEnd = -Double.infinity

    init(files: ModelFiles = ModelFiles()) { self.files = files }

    private static var newRecording: Recording {
        Recording(wholeSentences: true, side: MouthFrame.learningSide)
    }

    var sentence: String { queue.first ?? "" }
    var canGoBack: Bool { !readings.isEmpty }
    var total: Int { readings.count + queue.count }
    /// The user can leave out ten sentences. After that, the skipped ones come back.
    static let minimum = sentences.count - 10

    func read() {
        guard ![.starting, .reading, .learning].contains(stage) else { return }
        stage = .starting
        let last = work
        work = Task {
            await last?.value // A pause stops the camera first.
            // The user looks at the screen and touches no key for minutes.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Learning a face")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            guard !queue.isEmpty else { // Learning failed. The sentences are still here.
                await learn()
                return
            }
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                stage = .problem("Allow camera access in System Settings, then try again.")
                return
            }
            do {
                try await camera.start { self.receive($0) } // The stop below ends this capture.
                try Task.checkCancellation()
                begin()
                while stage == .reading {
                    try await Task.sleep(for: .milliseconds(500))
                    if lastFrame.duration(to: .now) > .seconds(4) || lastFace.duration(to: .now) > .seconds(30) {
                        pause()
                    }
                }
            } catch is CancellationError {
            } catch {
                stage = .problem("The camera is not available. Close other apps that use it and try again.")
            }
            await camera.stop()
            if queue.isEmpty { await learn() }
        }
    }

    /// Start with a clear track. Separate from `read`, so tests need no camera.
    func begin() {
        recording = Self.newRecording
        lastFrame = .now
        lastFace = .now
        hint = .ready
        stage = .reading
    }

    func pause() {
        guard stage == .reading else { return }
        preview = nil
        stage = .paused
        work?.cancel()
    }

    func skip() {
        guard stage == .reading else { return }
        skipped.append(queue.removeFirst())
        advance()
    }

    func goBack() {
        guard stage == .reading, let last = readings.popLast() else { return }
        queue.insert(last.text, at: 0)
        recording = Self.newRecording
        hint = .ready
    }

    /// Forget the video. The sheet calls this when it closes.
    func stop() {
        work?.cancel()
        readings = []
        preview = nil
        Task { await camera.stop() }
    }

    func receive(_ frame: MouthFrame?) {
        guard stage == .reading else { return }
        lastFrame = .now
        guard let frame else {
            // Half a sentence teaches the wrong words. Start it again.
            if lastFace.duration(to: .now) > .milliseconds(320) {
                recording = Self.newRecording
                preview = nil
                hint = .noFace
            }
            return
        }
        lastFace = .now
        if hint == .noFace { hint = .ready }
        recording.append(frame)
        while stage == .reading, let window = recording.next() { accept(window) }
        if stage == .reading, recording.isMoving { hint = .reading }
        if stage == .reading, frame.time - lastPreview >= 0.08 || frame.time < lastPreview {
            lastPreview = frame.time
            preview = frame.image
        }
    }

    private func accept(_ window: Recording.Window) {
        // The rest of a reading that was too long is not the next sentence.
        let long = window.frames.count > 250 || window.frames[0].time - longEnd < 0.5
        if long {
            longEnd = window.frames[window.frames.count - 1].time
            hint = .long
            return
        }
        // Nobody reads faster than one letter per frame.
        guard window.frames.count >= sentence.count else { hint = .short; return }
        readings.append(.init(text: queue.removeFirst(), pixels: window.pixels))
        advance()
    }

    private func advance() {
        recording = Self.newRecording
        hint = .ready
        guard queue.isEmpty else { return }
        if readings.count < Self.minimum {
            swap(&queue, &skipped)
        } else {
            preview = nil
            stage = .learning
        }
    }

    private func learn() async {
        progress = 0
        stage = .learning
        do {
            let score = try await files.learnFace(from: readings) { self.progress = $0 }
            stage = .learned(before: score.before, after: score.after)
            readings = []
        } catch {
            guard !Task.isCancelled else { return }
            stage = .problem(error.localizedDescription)
        }
    }

    /// Plain sentences with common sounds and prompt words. The app cuts each one into the
    /// same tokens as the tools that trained the model.
    static let sentences = [
        "Please move the meeting to Friday afternoon at three.",
        "My phone battery is almost empty again, so be quick.",
        "Could you check why the last build failed this morning?",
        "She bought five fresh peaches and some bread at the market.",
        "Write a short message to thank the whole team for their work.",
        "The weather should be much better by the end of the weekend.",
        "Add a button that opens the settings page in a new window.",
        "We usually have breakfast in the kitchen before we leave.",
        "Change the color of the title from orange to dark blue.",
        "I forgot where I put my house keys and my jacket.",
        "Explain this function in very simple words, please.",
        "The bus was half an hour late because of heavy traffic.",
        "Which of these two pictures do you like more?",
        "Remove the old files and then run all the tests again.",
        "They watched a funny movie about a huge dog and a lazy fox.",
        "Send me the address and I will meet you there after lunch.",
        "Make the first paragraph shorter and a bit more friendly.",
        "Our neighbors are painting their front door green.",
        "What time does the pharmacy close on Sunday?",
        "Find every place in the project where we use this name.",
        "He plays the piano while his brother cooks for everybody.",
        "Open a new tab and search for cheap flights in October.",
        "The soup needs more salt, some onion and a little pepper.",
        "Can you give me three ideas for a birthday gift?",
        "Put the most important numbers at the top of the page.",
        "Both children fell asleep during the long drive home.",
        "Fix the spelling mistakes but keep my own style.",
        "There is a small bridge over the river behind the school.",
        "Show me an example of a good answer to this question.",
        "I would rather walk than wait here for another taxi.",
        "Turn this list into a table with four equal columns.",
        "The doctor asked how often my shoulder hurts at night.",
        "Do not change anything outside of this folder without asking me.",
        "We saved enough money for a long trip to Japan next year.",
        "Tell them that I agree with their proposal and the new price.",
        "A gentle wind moved the yellow leaves above our heads.",
        "Compare both versions and choose the one that is faster.",
        "You should visit the museum when you have the chance.",
        "Please speak slowly, because the room is very noisy.",
        "Thanks for your help, I really enjoyed working with you.",
        "Remind me to call my mother when I get home this evening.",
        "The new version works much better than the one before.",
        "Is there anything else we need to buy for the party?",
        "Create a simple plan with five clear steps for this job.",
        "Everyone laughed when the power went out in the middle of the show.",
        "Let me know when you are ready and we can begin.",
    ]
}

struct FaceGuide: View {
    let state: Dictation
    @State var lesson = FaceLesson()
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var light: Bool { scheme == .light }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                ComillaBackdrop(light: light)
                if let preview = lesson.preview {
                    MouthPreview(frame: preview)
                } else {
                    ComillaMark().frame(width: 76, height: 76)
                        .foregroundStyle(light ? Color.vermilion : .lemon)
                }
            }
            .frame(height: 124)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            content
            Spacer(minLength: 0)
            buttons
        }
        .multilineTextAlignment(.center)
        .padding(18).frame(width: 402, height: 430).tint(.coral)
        .interactiveDismissDisabled([.reading, .learning].contains(lesson.stage))
        .onDisappear { lesson.stop() }
        .onChange(of: lesson.sentence) { announce(lesson.sentence) }
        .onChange(of: lesson.hint) {
            if ![.ready, .reading].contains(lesson.hint) { announce(lesson.hint.rawValue) }
        }
        .onChange(of: lesson.stage) {
            state.refreshFace()
            if lesson.stage == .reading { announce(lesson.sentence) }
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }

    @ViewBuilder private var content: some View {
        switch lesson.stage {
        case .intro where state.usesCustomModel:
            message("Teach Comilla your face",
                    "This works with the default English model. To use it, open Settings, then Advanced, and choose Default.")
        case .intro where state.hasFace:
            message("Comilla knows your face",
                    "English dictation uses it now. Teach it again if your light, camera or beard changed a lot. Delete it to go back to the plain model.")
        case .intro:
            message("Teach Comilla your face",
                    "Read \(FaceLesson.sentences.count) short sentences from the screen, aloud or without voice. This takes about five minutes. Then your Mac learns for a few minutes. Most people get fewer wrong words.")
            Label("Video stays in memory only. No microphone.", systemImage: "lock.fill")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.top, 12)
        case .reading:
            VStack(spacing: 12) {
                counter
                Text(lesson.sentence)
                    .font(.system(size: 22, weight: .semibold)).tracking(-0.4)
                    .frame(maxWidth: .infinity).frame(height: 84)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(lesson.sentence).transition(.opacity)
                Text(lesson.hint.rawValue).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: lesson.sentence)
        case .starting:
            message("Starting the camera…", "Get ready to read the first sentence.")
        case .paused:
            VStack(spacing: 14) {
                counter
                message("Paused", "The camera is off. Your sentences stay in memory until you close this window.")
            }
        case .learning:
            message("Learning your face…", "This takes a few minutes. You can use other apps, but not dictation. Keep this window open.")
            HStack(spacing: 10) {
                ProgressView(value: lesson.progress).accessibilityLabel("Learning")
                Text(lesson.progress, format: .percent.precision(.fractionLength(0)))
                    .font(.callout.monospacedDigit()).frame(width: 42, alignment: .trailing).accessibilityHidden(true)
            }
            .frame(maxWidth: 288).padding(.top, 16)
        case .learned(let before, let after) where after <= before:
            message("Comilla knows your face",
                    before == after ? "The last sentences show no difference yet. Try it with your own words. You can delete it here at any time."
                        : "Wrong words in the last sentences went from \(before) to \(after). English dictation uses your face from now on.")
        case .learned:
            message("Nothing changed", "The new version made more mistakes in the last sentences, so Comilla did not keep it. Try again with light on your face.")
        case .problem(let text):
            message("That did not work", text)
        }
    }

    private var counter: some View {
        HStack(spacing: 10) {
            ProgressView(value: Double(lesson.readings.count), total: Double(lesson.total))
                .accessibilityLabel("Sentences")
            Text("\(lesson.readings.count) of \(lesson.total)")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
        }
        .frame(maxWidth: 288)
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 22, weight: .semibold)).tracking(-0.5)
                .accessibilityAddTraits(.isHeader)
            Text(detail).font(.system(size: 14)).lineSpacing(2).foregroundStyle(.primary.opacity(0.82))
                .frame(maxWidth: 338).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            switch lesson.stage {
            case .reading:
                Button("Go back") { lesson.goBack() }.disabled(!lesson.canGoBack)
                    .help("Read the previous sentence again")
                Button("Skip") { lesson.skip() }
                Spacer()
                Button("Pause") { lesson.pause() }.keyboardShortcut(.cancelAction)
            case .paused:
                Button("Stop") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Continue") { lesson.read() }.keyboardShortcut(.defaultAction)
            case .starting, .learning:
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            case .learned:
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            case .intro, .problem:
                if state.hasFace {
                    Button("Delete…", role: .destructive) { confirming = true }
                        .confirmationDialog("Delete what Comilla learned about your face?", isPresented: $confirming) {
                            Button("Delete", role: .destructive) { state.forgetFace() }
                        }
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if !state.usesCustomModel {
                    Button(lesson.readings.isEmpty ? (state.hasFace ? "Teach again" : "Start") : "Try again") { lesson.read() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .controlSize(.large)
    }
}
