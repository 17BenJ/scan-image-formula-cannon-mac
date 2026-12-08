import SwiftUI
import AppKit

/// Éléments visuels partagés : cartes, en-têtes de section, états vides.
enum Theme {
    static let cornerRadius: CGFloat = 12
    static let cardPadding: CGFloat = 16
    static let spacing: CGFloat = 16

    static var cardBackground: Color { Color(nsColor: .controlBackgroundColor) }
    static var windowBackground: Color { Color(nsColor: .windowBackgroundColor) }
    static var separator: Color { Color(nsColor: .separatorColor) }
}

private struct CardModifier: ViewModifier {
    var padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .fill(Theme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .strokeBorder(Theme.separator.opacity(0.6), lineWidth: 1)
            )
    }
}

extension View {
    /// Présente la vue dans une carte arrondie.
    func card(padding: CGFloat = Theme.cardPadding) -> some View {
        modifier(CardModifier(padding: padding))
    }
}

/// En-tête de section avec icône.
struct SectionHeader: View {
    let title: String
    let systemImage: String
    var subtitle: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.semibold))
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Message affiché lorsqu'une liste est vide.
struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Pastille d'état : verte si tout va bien, orange sinon.
struct StatusDot: View {
    let isOK: Bool

    var body: some View {
        Image(systemName: isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(isOK ? Color.green : Color.orange)
            .imageScale(.medium)
    }
}

/// Ligne « libellé — contrôle » utilisée dans les colonnes de réglages.
struct SettingRow<Content: View>: View {
    let label: String
    var help: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.subheadline.weight(.medium))
            content()
            if let help {
                Text(help)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Date {
    /// « 8 déc. 2026 à 14:32 »
    var shortFrench: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: self)
    }

    /// « décembre 2026 »
    var monthYearFrench: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "LLLL yyyy"
        return formatter.string(from: self)
    }
}

extension Int64 {
    /// Taille de fichier lisible (« 2,4 Mo »).
    var fileSizeDescription: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
