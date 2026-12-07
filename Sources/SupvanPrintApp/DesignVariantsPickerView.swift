#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Compact visually comparable picker for on-device layout alternatives.
/// Shared by Describe a Label and Scoped Draft Edit so both surfaces show exact 1-bit
/// previews, measured dot heights, approximate read-distance guidance, locked-fact badges,
/// actual scan warnings and VoiceOver labels inside one compact window.
struct DesignVariantsPickerView: View {
    let comparison: DesignVariants.Comparison
    @Binding var selectedID: String
    let isCheckingScan: Bool

    private var selectedVariant: DesignVariants.Variant? {
        comparison.variants.first { $0.id == selectedID } ?? comparison.variants.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !comparison.lockedFacts.summaryBadges.isEmpty {
                lockedFactsBar
            }

            // Visually comparable alternative cards rendered with the local 1-bit Renderer.
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 8) {
                    ForEach(comparison.variants) { variant in
                        variantCard(variant, isSelected: variant.id == selectedVariant?.id)
                    }
                }
                .padding(.vertical, 2)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Layout alternatives, \(comparison.variants.count) options")

            if let selected = selectedVariant {
                selectedPreviewPanel(selected)
            }

            if !comparison.unavailablePresets.isEmpty {
                unavailableSection
            }
        }
    }

    private var lockedFactsBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Label("Locked:", systemImage: "lock.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(comparison.lockedFacts.summaryBadges, id: \.self) { badge in
                        Text(badge)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary.opacity(0.6), in: Capsule())
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Locked facts preserved verbatim: \(comparison.lockedFacts.summaryBadges.joined(separator: ", "))")
    }

    private func variantCard(_ variant: DesignVariants.Variant, isSelected: Bool) -> some View {
        Button {
            selectedID = variant.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text(variant.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: statusSymbol(for: variant))
                        .font(.caption2)
                        .foregroundStyle(statusColor(for: variant))
                        .accessibilityHidden(true)
                }

                ZStack {
                    Color(nsColor: .textBackgroundColor)
                    GeometryReader { geo in
                        let scale = min(
                            1.5,
                            (geo.size.width - 8) / CGFloat(max(1, variant.bitmap.width)),
                            (geo.size.height - 6) / CGFloat(max(1, variant.bitmap.height))
                        )
                        DotsImage(bitmap: variant.bitmap, printed: variant.printed, pointsPerDot: max(0.15, scale))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.3), lineWidth: 0.75))

                Text(cardMetricCaption(for: variant))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .frame(width: 168, alignment: .leading)
            .background(
                isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(variant.accessibilityDescription)
        .accessibilityHint(isSelected ? "Currently selected alternative." : "Select to compare this layout alternative.")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectedPreviewPanel(_ variant: DesignVariants.Variant) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(variant.title).font(.callout.weight(.semibold))
                Text("— \(variant.summary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                if isCheckingScan {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Checking scan…").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }

            GeometryReader { geometry in
                let scale = min(
                    2,
                    geometry.size.width / CGFloat(max(1, variant.bitmap.width)),
                    geometry.size.height / CGFloat(max(1, variant.bitmap.height))
                )
                DotsImage(bitmap: variant.bitmap, printed: variant.printed, pointsPerDot: max(0.2, scale))
                    .border(.secondary.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("\(variant.title) 1-bit printer-dot preview")
            }
            .frame(height: 82)

            if !variant.textMeasurements.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(variant.textMeasurements) { m in
                        HStack(spacing: 6) {
                            Text("\(m.role):")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 66, alignment: .leading)
                            Text("\(m.fontFamily.title) · \(m.measuredDotsSummary)")
                                .font(.caption2.monospacedDigit())
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Text(comparison.readDistanceDisclaimer)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !variant.changesFromBaseline.isEmpty && variant.kind != .keepCurrent {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Changes:").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(variant.changesFromBaseline.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let scan = variant.scanReport, scan.hasCodes {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: scanSymbol(scan.status))
                        .font(.caption)
                        .foregroundStyle(scanColor(scan.status))
                        .accessibilityHidden(true)
                    Text(scan.summary)
                        .font(.caption2)
                        .foregroundStyle(scan.status == .pass ? .secondary : scanColor(scan.status))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }

            if !variant.allWarnings.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(variant.allWarnings, id: \.self) { warning in
                        Text("• \(warning)")
                            .font(.caption2)
                            .foregroundStyle(variant.hasBlockingIssues ? .red : .orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Warnings: \(variant.allWarnings.joined(separator: ". "))")
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private var unavailableSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Presets omitted where locked data does not fit:")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(comparison.unavailablePresets) { item in
                Text("• \(item.title): \(item.reason)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func cardMetricCaption(for variant: DesignVariants.Variant) -> String {
        if variant.kind == .keepCurrent {
            if let primary = variant.primaryTextMeasurement {
                return "Unchanged · \(primary.capHeightDots) dots"
            }
            return "Unchanged"
        }
        if let primary = variant.primaryTextMeasurement {
            return "\(primary.capHeightDots) dots · \(primary.approximateReadDistanceLabel)"
        }
        return "\(variant.template.elements.count) layers"
    }

    private func statusSymbol(for variant: DesignVariants.Variant) -> String {
        if variant.hasBlockingIssues { return "xmark.octagon.fill" }
        if !variant.allWarnings.isEmpty { return "exclamationmark.triangle.fill" }
        return "checkmark.circle.fill"
    }

    private func statusColor(for variant: DesignVariants.Variant) -> Color {
        if variant.hasBlockingIssues { return .red }
        if !variant.allWarnings.isEmpty { return .orange }
        return .green
    }

    private func scanSymbol(_ status: ScanPreflight.Severity) -> String {
        switch status {
        case .pass: return "qrcode.viewfinder"
        case .warning: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        }
    }

    private func scanColor(_ status: ScanPreflight.Severity) -> Color {
        switch status {
        case .pass: return .green
        case .warning: return .orange
        case .fail: return .red
        }
    }
}
#endif
