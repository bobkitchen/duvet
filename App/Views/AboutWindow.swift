import AppKit
import SwiftUI

/// About Duvet: the version, and the notices for everything it's built
/// on, each with its full licence text.
struct AboutWindow: View {
    static let id = "about"

    private struct Part: Identifiable {
        let name: String
        let detail: String
        let licence: String
        let file: String
        var id: String { name }
    }

    private let parts: [Part] = [
        Part(name: "DeepFilterNet 3", detail: "Noise removal. © 2021 Hendrik Schröter. Core ML conversion by aufklarer (Apache 2.0).",
             licence: "MIT", file: "DeepFilterNet"),
        Part(name: "Sidon v0.1", detail: "Studio voice restoration, downloaded when first used. © 2025 sarulab-speech; built on Meta's w2v-BERT 2.0 (MIT). Core ML conversion by aufklarer (MIT).",
             licence: "MIT", file: "Sidon"),
        Part(name: "NVIDIA RE-USE", detail: "Deep style, downloaded when first used. © NVIDIA Corporation.",
             licence: "OpenMDW 1.1", file: "RE-USE-LICENSE"),
        Part(name: "Parakeet TDT 0.6B v3", detail: "Transcribes the words, downloaded when first used. © NVIDIA Corporation. Core ML conversion and FluidAudio by FluidInference (Apache 2.0).",
             licence: "CC BY 4.0", file: "Parakeet"),
        Part(name: "Sparkle", detail: "Software updates. © Andy Matuschak and the Sparkle Project, with bsdiff, sais-lite and ed25519.",
             licence: "MIT and others", file: "Sparkle"),
    ]

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Duvet").font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.flatInk)
                    Text(version).font(.flatMeta).foregroundStyle(Color.flatInk2)
                    HStack(spacing: 10) {
                        Text("© 2026 Bob Kitchen · MIT licence")
                        licenceButton("Licence", file: "Voiceover")
                    }
                    .font(.flatMeta)
                    .foregroundStyle(Color.flatInk2)
                }
            }
            .padding(20)
            Hairline()
            Text("Built with")
                .font(.flatHeading)
                .foregroundStyle(Color.flatInk)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 4)
            ForEach(parts) { part in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(part.name).font(.flatLabel).foregroundStyle(Color.flatInk)
                        Text(part.detail).font(.flatMeta).foregroundStyle(Color.flatInk2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    licenceButton(part.licence, file: part.file)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            Spacer(minLength: 16)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.flatWindow)
        .tint(.flatInk)
    }

    private func licenceButton(_ title: String, file: String) -> some View {
        Button(title) {
            let url = Bundle.main.url(forResource: file, withExtension: "txt", subdirectory: "Licenses")
                ?? Bundle.main.url(forResource: file, withExtension: "txt")
            if let url { NSWorkspace.shared.open(url) }
        }
        .buttonStyle(.flatQuiet)
        .font(.system(size: 12, weight: .medium))
        .help("Show the full licence text")
    }
}
