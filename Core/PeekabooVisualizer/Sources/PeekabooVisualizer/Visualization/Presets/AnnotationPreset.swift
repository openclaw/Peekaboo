import CoreGraphics
import Foundation
import PeekabooFoundation

/// Annotation-style visualization with rectangle overlays and persistent labels
@MainActor
public struct AnnotationVisualizationPreset: ElementStyleProvider {
    public let indicatorStyle: IndicatorStyle = .rectangle

    public let showsLabels: Bool = true // Always show labels
    public let supportsHoverState: Bool = false // No hover effects

    /// Base fill opacity for rectangles
    private let fillOpacity: Double = 0.15

    /// Enhanced fill opacity for selected elements
    private let selectedFillOpacity: Double = 0.25

    public init() {}

    public func style(for category: ElementCategory, state: ElementVisualizationState) -> ElementStyle {
        let baseColor = PeekabooColorPalette.color(for: category)

        switch state {
        case .normal, .hovered:
            return self.normalStyle(color: baseColor)
        case .selected:
            return self.selectedStyle(color: baseColor)
        case .disabled:
            return self.disabledStyle()
        }
    }

    private func normalStyle(color: CGColor) -> ElementStyle {
        ElementStyle(
            primaryColor: color,
            fillOpacity: self.fillOpacity,
            strokeWidth: 2.5,
            strokeOpacity: 1.0,
            cornerRadius: 4.0,
            shadow: nil,
            labelStyle: LabelStyle(
                fontSize: 12,
                fontWeight: .bold,
                backgroundColor: color,
                textColor: CGColor(gray: 1, alpha: 1),
                padding: LabelStyle.EdgeInsets(horizontal: 8, vertical: 4)))
    }

    private func selectedStyle(color: CGColor) -> ElementStyle {
        ElementStyle(
            primaryColor: color,
            fillOpacity: self.selectedFillOpacity,
            strokeWidth: 3.0,
            strokeOpacity: 1.0,
            cornerRadius: 4.0,
            shadow: ShadowStyle(
                color: color.copy(alpha: 0.4)!,
                radius: 6,
                offsetX: 0,
                offsetY: 2),
            labelStyle: LabelStyle(
                fontSize: 13,
                fontWeight: .bold,
                backgroundColor: color,
                textColor: CGColor(gray: 1, alpha: 1),
                padding: LabelStyle.EdgeInsets(horizontal: 10, vertical: 5)))
    }

    private func disabledStyle() -> ElementStyle {
        ElementStyle(
            primaryColor: PeekabooColorPalette.control,
            fillOpacity: 0.1,
            strokeWidth: 1.5,
            strokeOpacity: 0.5,
            cornerRadius: 4.0,
            shadow: nil,
            labelStyle: LabelStyle(
                fontSize: 11,
                fontWeight: .medium,
                backgroundColor: CGColor(gray: 0.5, alpha: 0.8),
                textColor: CGColor(gray: 1, alpha: 0.9),
                padding: LabelStyle.EdgeInsets(horizontal: 6, vertical: 3)))
    }
}
