import MPCMSKit
import SwiftUI

struct MarkdownPreviewView: View {
    let markdown: String

    private var blocks: [MarkdownBlock] {
        MarkdownBlockParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if blocks.isEmpty {
                Text("Nothing to preview yet.")
                    .foregroundStyle(.secondary)
                    .italic()
            } else {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    MarkdownBlockView(block: block)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .heading(let level, let text):
            inlineMarkdownText(text)
                .font(headingFont(for: level))
                .fontWeight(.bold)
                .padding(.top, level <= 2 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)

        case .paragraph(let text):
            inlineMarkdownText(text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)

        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty {
                    Text(language.uppercased())
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(code)
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

        case .blockquote(let innerBlocks):
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(.secondary.opacity(0.5))
                    .frame(width: 3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(innerBlocks.enumerated()), id: \.offset) { _, child in
                        MarkdownBlockView(block: child)
                    }
                }
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

        case .unorderedList(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .fontWeight(.bold)
                            .accessibilityHidden(true)
                        inlineMarkdownText(item)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .orderedList(let start, let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(start + offset).")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        inlineMarkdownText(item)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .thematicBreak:
            Divider()
                .padding(.vertical, 4)

        case .image(let alt, let url):
            if AppState.isSafeWebURL(url) {
                VStack(alignment: .leading, spacing: 4) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .accessibilityLabel(alt.isEmpty ? "Embedded image" : alt)
                        case .failure:
                            Label("Could not load image", systemImage: "photo")
                                .foregroundStyle(.secondary)
                        case .empty:
                            ProgressView()
                        @unknown default:
                            EmptyView()
                        }
                    }
                    .id(url)
                    .frame(maxWidth: .infinity)
                    .frame(height: 280)
                    .padding(8)
                    .background(StudioTheme.card, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(StudioTheme.border, lineWidth: 1)
                    )
                    if !alt.isEmpty {
                        Text(alt)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func inlineMarkdownText(_ raw: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if var attributed = try? AttributedString(markdown: raw, options: options) {
            // Strip non-HTTP(S) link schemes (e.g. shortcuts://, file://, ssh://) for safety.
            for run in attributed.runs {
                if let link = run.link, !AppState.isSafeWebURL(link) {
                    attributed[run.range].link = nil
                }
            }
            return Text(attributed)
        }
        return Text(raw)
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: .title
        case 2: .title2
        case 3: .title3
        case 4: .headline
        default: .subheadline
        }
    }
}
