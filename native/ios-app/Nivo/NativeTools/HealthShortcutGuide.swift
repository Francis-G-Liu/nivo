import SwiftUI
import UIKit

/// Settings › Connectors › System Permissions › Health, when this signing cannot carry HealthKit.
///
/// Health needs `com.apple.developer.healthkit`, which only a paid Apple Developer membership can
/// put in a profile; a free Apple ID can never show the Health prompt. Shortcuts holds the Health
/// permission itself, so it can read what the owner allows and save it where Nivo reads it. This
/// page is the one-time setup, with the template that keeps the file's format right.
struct HealthShortcutGuide: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("The Health permission belongs to the Health data, and only a paid Apple Developer membership can put it in Nivo's signature. Shortcuts is allowed to read Health without that, so it reads the numbers and saves them where Nivo reads them.")
                } footer: {
                    Text("This is a one-time setup. Nivo reads the file every time you ask about Health.")
                        .settingsFooter()
                }

                Section {
                    ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("\(index + 1)")
                                .font(.allo(.footnote, .semibold))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 16, alignment: .trailing)
                            Text(step)
                        }
                    }
                } header: {
                    Text("Read Health in Shortcuts").settingsHeader()
                }

                Section {
                    Text(verbatim: HealthFile.template)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = HealthFile.template
                        copied = true
                    } label: {
                        Label(copied ? "Template Copied" : "Copy the Template",
                              systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                    }
                    .accessibilityIdentifier("healthGuide.copy")
                } header: {
                    Text("The File").settingsHeader()
                } footer: {
                    Text("One number per line: the name, the value, the date. Water is millilitres, sleep is seconds, weight is kilograms. Save it as health.txt into On My iPhone › Nivo, which is Nivo's own folder in Files.")
                        .settingsFooter()
                }

                Section {
                    Button {
                        open("shortcuts://")
                    } label: {
                        Label("Open Shortcuts", systemImage: "square.2.layers.3d")
                    }
                    Button {
                        open("x-apple-health://")
                    } label: {
                        Label("Open Health", systemImage: "heart.text.square")
                    }
                }
            }
            .navigationTitle(AppLocalization.text("Health from Shortcuts"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { openURL(url) }
    }

    static let steps: [LocalizedStringKey] = [
        "Open Shortcuts, tap + and name the shortcut Nivo Health.",
        "Add Find Health Samples and choose one type: Steps, Water, Sleep, Heart Rate or Weight. Set it to today's samples, then start a line for it in the next step. Add it once per number you want.",
        "Add a Text action, paste the template from below, and replace each example number with the matching variable from Find Health Samples.",
        "Add Save File, name it health.txt, and choose On My iPhone › Nivo.",
        "Add an automation that runs it every morning, so the file is fresh when you ask Nivo about today.",
    ]
}
