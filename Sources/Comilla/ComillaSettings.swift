import SwiftUI
import UniformTypeIdentifiers

struct ComillaSettings: View {
    let state: Dictation
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ModelFiles.customPreference) private var useCustom = false
    @State private var advanced = false
    @State private var choosing = false
    @State private var customName = ModelFiles().customName
    @State private var importing: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Settings").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 8) {
                Text("Dictation shortcuts").font(.headline)
                HStack(spacing: 22) {
                    ForEach(state.shortcuts, id: \.key) { shortcut in
                        Toggle(shortcut.key.label, isOn: state.binding(for: shortcut))
                            .toggleStyle(.switch).controlSize(.small)
                    }
                }
                if state.shortcuts.contains(where: \.conflict) {
                    Text("A shortcut is in use. Release it in the other app and try again.")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("Permissions").font(.headline)
                HStack {
                    Button("Camera…") { state.openSettings(.camera) }
                    Button("Accessibility…") { state.openSettings(.accessibility) }
                }
            }
            if state.languages.contains(.english) {
                Divider()
                DisclosureGroup(isExpanded: $advanced) {
                    modelSettings.padding(.top, 10)
                } label: {
                    Text("Advanced").font(.headline)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(importing != nil)
            }
        }
        .padding(22).frame(width: 380).tint(.coral)
        .fileImporter(isPresented: $choosing,
                      allowedContentTypes: [UTType(filenameExtension: "safetensors") ?? .data]) { result in
            do { try importFile(result.get()) } catch { self.error = error.localizedDescription }
        }
        .interactiveDismissDisabled(importing != nil)
        .onDisappear { importing?.cancel() }
    }

    private var modelSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("English model").font(.headline)
            if let customName {
                Picker("English model", selection: $useCustom) {
                    Text("Default · Auto-AVSR Base").tag(false)
                    Text(customName).lineLimit(1).truncationMode(.middle).tag(true)
                }
                .labelsHidden().pickerStyle(.radioGroup).disabled(importing != nil)
            }
            Text("Use a trusted .safetensors file: FLARE packed for Comilla, or Auto-AVSR Base with the default English vocabulary. Comilla keeps a local copy.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let importing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking model…")
                    Spacer()
                    Button("Cancel") { importing.cancel() }
                }
            } else {
                Button(customName == nil ? "Choose custom model…" : "Replace custom model…") {
                    error = nil
                    choosing = true
                }
            }
        }
    }

    private func importFile(_ file: URL) {
        importing = Task {
            defer { importing = nil }
            do {
                try await ModelFiles().importEnglish(from: file)
                customName = file.lastPathComponent
                useCustom = true
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
