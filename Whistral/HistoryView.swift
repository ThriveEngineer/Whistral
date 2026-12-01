//
//  HistoryView.swift
//  Whistral
//
//  Searchable transcript history: lists all persisted transcripts (newest
//  first) with live search; clicking a row copies it to the clipboard.
//

import AppKit
import SwiftUI

struct HistoryView: View {

    @ObservedObject private var model = AppModel.shared
    @State private var searchText = ""

    private var filtered: [String] {
        let history = model.recentTranscripts
        guard !searchText.isEmpty else { return history }
        return history.filter { $0.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        List {
            if filtered.isEmpty {
                Text(model.recentTranscripts.isEmpty ? "No transcripts yet" : "No matching transcripts")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(filtered.enumerated()), id: \.offset) { _, text in
                    HistoryRow(text: text)
                        .onTapGesture {
                            copyToClipboard(text)
                        }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Search transcripts")
    }

    private func copyToClipboard(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct HistoryRow: View {
    let text: String

    var body: some View {
        let preview = text.count > 120 ? String(text.prefix(120)) + "…" : text
        Text(preview)
            .lineLimit(2)
            .help("Copy to clipboard")
    }
}
