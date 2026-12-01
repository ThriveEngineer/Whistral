//
//  WhatsNewView.swift
//  Whistral
//
//  "What's new in vX.Y.Z" sheet shown once per version on the first
//  launch after an update. Purely informational and dismissible.
//

import SwiftUI

struct WhatsNewView: View {

    let version: String

    /// Static release highlights, keyed by marketing version.
    /// Unknown versions fall back to a generic message.
    private static let highlightsByVersion: [String: [String]] = [
        "0.7.0": [
            "Voice commands in 13 languages — say \"new paragraph\", \"comma\", \"bullet list\" and more in English, German, Spanish, French, Italian, Portuguese, Arabic, Dutch, Korean, Japanese, Russian, Chinese and Turkish.",
            "Opt-in idle model unload — free ~4 GB of memory after a period of inactivity (Settings → Engine).",
            "Search your dictation history from the menu bar's Recent Transcripts.",
            "This what's-new sheet — you'll see it once after each update.",
        ],
    ]

    private var highlights: [String] {
        Self.highlightsByVersion[version] ?? ["General improvements and bug fixes."]
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 28)
                    .accessibilityHidden(true)
                Text("What's new in v\(version)")
                    .font(.title2.weight(.semibold))
            }
            .padding(.bottom, 16)

            Divider()

            // Highlights
            VStack(alignment: .leading, spacing: 12) {
                ForEach(highlights, id: \.self) { highlight in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        Text(highlight)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(24)

            Divider()

            // Footer
            HStack {
                Spacer()
                Button("Got it") {
                    WhatsNewWindowController.shared.close()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: 420, height: 360)
    }
}
