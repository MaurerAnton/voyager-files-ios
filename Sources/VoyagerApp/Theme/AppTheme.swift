// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import VoyagerCore

public enum AppThemeColors {
    public static func primary(for palette: ThemePalette) -> Color {
        switch palette {
        case .system: return Color.accentColor
        case .light: return Color(red: 0.11, green: 0.42, blue: 0.88)
        case .dark: return Color(red: 0.30, green: 0.62, blue: 1.0)
        case .blue: return Color(red: 0.14, green: 0.44, blue: 0.90)
        case .teal: return Color(red: 0.08, green: 0.58, blue: 0.60)
        case .green: return Color(red: 0.16, green: 0.60, blue: 0.34)
        case .amber: return Color(red: 0.86, green: 0.56, blue: 0.08)
        case .crimson: return Color(red: 0.79, green: 0.17, blue: 0.25)
        case .violet: return Color(red: 0.55, green: 0.28, blue: 0.88)
        case .slate: return Color(red: 0.32, green: 0.39, blue: 0.49)
        case .ocean: return Color(red: 0.07, green: 0.38, blue: 0.66)
        case .forest: return Color(red: 0.14, green: 0.45, blue: 0.28)
        case .sunset: return Color(red: 0.88, green: 0.38, blue: 0.18)
        case .rose: return Color(red: 0.81, green: 0.22, blue: 0.45)
        case .indigo: return Color(red: 0.29, green: 0.25, blue: 0.75)
        case .cyan: return Color(red: 0.05, green: 0.57, blue: 0.74)
        case .lime: return Color(red: 0.43, green: 0.67, blue: 0.12)
        case .coral: return Color(red: 0.92, green: 0.42, blue: 0.36)
        case .plum: return Color(red: 0.50, green: 0.18, blue: 0.56)
        case .midnight: return Color(red: 0.18, green: 0.27, blue: 0.56)
        case .sand: return Color(red: 0.68, green: 0.54, blue: 0.36)
        }
    }

    public static func background(for palette: ThemePalette) -> Color {
        switch palette {
        case .dark, .violet, .slate, .ocean, .forest, .indigo, .midnight, .plum:
            return Color(uiColor: .systemBackground)
        default:
            return Color(uiColor: .secondarySystemBackground)
        }
    }
}

public struct VoyagerCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 6, x: 0, y: 2)
            )
    }
}

public struct FileIconView: View {
    public let file: FileItem
    public let size: CGFloat

    public init(file: FileItem, size: CGFloat = 30) {
        self.file = file
        self.size = size
    }

    public var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: size * 0.72))
            .foregroundStyle(iconColor)
            .frame(width: size, height: size)
    }

    private var symbolName: String {
        if file.isDirectory { return "folder.fill" }
        if file.isImage { return "photo.fill" }
        if file.isVideo { return "film.fill" }
        if file.isAudio { return "music.note" }
        if file.isPdf { return "doc.richtext.fill" }
        if file.isArchive { return "archivebox.fill" }
        if file.isApk { return "shippingbox.fill" }
        if file.isText { return "doc.text.fill" }
        return "doc.fill"
    }

    private var iconColor: Color {
        if file.isDirectory { return Color.accentColor }
        if file.isImage { return .pink }
        if file.isVideo { return .purple }
        if file.isAudio { return .orange }
        if file.isPdf { return .red }
        if file.isArchive { return .brown }
        if file.isApk { return .green }
        if file.isText { return .blue }
        return .secondary
    }
}

public struct LocalImageThumbnailView: View {
    public let url: URL
    public let size: CGFloat

    public var body: some View {
        if let uiImage = UIImage(contentsOfFile: url.path) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            Image(systemName: "photo.fill")
                .font(.system(size: size * 0.6))
                .foregroundStyle(.pink)
                .frame(width: size, height: size)
        }
    }
}

public struct BreadcrumbBar: View {
    public let path: String
    public let onSelect: (String) -> Void

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                let crumbs = PathUtilities.breadcrumbs(for: path)
                ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                    Button {
                        onSelect(crumb.path)
                    } label: {
                        Text(crumb.title)
                            .font(.caption.weight(index == crumbs.count - 1 ? .semibold : .regular))
                            .foregroundStyle(index == crumbs.count - 1 ? .primary : .secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    if index < crumbs.count - 1 {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

public struct EmptyStateCard: View {
    public let icon: String
    public let title: String
    public let message: String

    public var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 38))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
    }
}

public enum DateDisplayFormatter {
    private static let dateTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()

    public static func string(from date: Date) -> String {
        dateTimeFormatter.string(from: date)
    }

    public static func string(fromMillis millis: Int64) -> String {
        dateTimeFormatter.string(from: Date(timeIntervalSince1970: Double(millis) / 1000.0))
    }
}
