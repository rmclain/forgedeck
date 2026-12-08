import ForgeDeckKit
import SwiftUI

/// The programs agent skills call (ffmpeg, ImageMagick, jq, and so on), on the first-run screen: what is missing,
/// and one button that installs it with Homebrew, or Homebrew first when it isn't here.
struct EssentialsCard: View {
    @Environment(AppModel.self) private var model
    /// On the Overview the card can be closed for good; on the first-run screen it can't.
    var dismissible = false

    var body: some View {
        let _ = model.toolsVersion
        let missing = model.missingEssentials
        SurfaceCard {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(alignment: .top, spacing: Space.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tools your agents' skills use").kitType(.cardTitle)
                        Text(missing.isEmpty ? "Everything agent skills usually call is installed on this Mac."
                             : "Skills call these programs to work with video, images, PDFs, documents, JSON, and GitHub. \(missing.count) of \(Toolbox.essentials.count) are not installed.")
                            .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: Space.md)
                    EssentialsButton()
                    if dismissible {
                        IconButton(.xmark, label: "Don't suggest these again. They stay in the Toolbox.") { model.essentialsDismissed = true }
                    }
                }
                VStack(spacing: 0) {
                    ForEach(Toolbox.essentials) { spec in row(spec) }
                }
                .background(Ink.panel, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous).strokeBorder(Ink.line, lineWidth: Metric.hairline))
                HStack(spacing: Space.sm) {
                    Text("Each installs with Homebrew, in the background. Apps agents can drive, like Blender, Firefox, Figma, and Godot, are in the Toolbox.")
                        .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Space.sm)
                    Button("Browse Apps") { model.go(.toolbox) }.buttonStyle(.kit(.link)).fixedSize()
                }
            }
        }
        .frame(maxWidth: dismissible ? .infinity : 640)
    }

    private func row(_ spec: ToolSpec) -> some View {
        let status = model.missingEssentials.contains(spec) ? .missing : Toolbox.status(spec)
        return HStack(alignment: .firstTextBaseline, spacing: Space.md) {
            Text(spec.name).kitType(.labelMedium, Ink.text).frame(width: 96, alignment: .leading) // grid: ok name column
            Text(spec.summary).kitType(.meta, Ink.text2).lineLimit(1).help(spec.why)
            Spacer(minLength: Space.sm)
            if model.installingTools.contains(spec.id) {
                Text("Installing…").kitType(.meta, Ink.text2)
            } else {
                ToolStatusLabel(status: status)
            }
        }
        .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
        .accessibilityElement(children: .combine)
    }
}

/// Install Homebrew, or install the missing essentials with it.
struct EssentialsButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = model.toolsVersion
        let missing = model.missingEssentials
        let busy = missing.contains { model.installingTools.contains($0.id) }
        if !Homebrew.isInstalled {
            Button("Install Homebrew") { model.installHomebrew() }
                .buttonStyle(.kit(.secondary, compact: true))
                .help("Downloads Homebrew's official installer from \(Homebrew.homepage) and runs it in a terminal. It asks for your Mac password.")
        } else if busy {
            HStack(spacing: Space.xs) {
                ProgressView().controlSize(.small)
                Text("Installing…").kitType(.label, Ink.text2)
            }
            .accessibilityElement(children: .combine)
        } else if !missing.isEmpty {
            Button("Install \(missing.count) with Homebrew") { model.installEssentials(missing) }
                .buttonStyle(.kit(.secondary, compact: true))
                .help("brew install " + missing.map(\.id).joined(separator: " ") + ", one at a time in the background")
        }
    }
}
