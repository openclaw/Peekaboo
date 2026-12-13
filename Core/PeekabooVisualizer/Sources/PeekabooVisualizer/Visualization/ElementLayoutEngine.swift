import CoreGraphics
import Foundation
import PeekabooFoundation

/// Handles layout calculations for element visualization
@MainActor
public final class ElementLayoutEngine {
    public init() {}

    // MARK: - Indicator Positioning

    /// Calculate position for element indicator
    /// - Parameters:
    ///   - bounds: Element bounds
    ///   - style: Indicator style
    /// - Returns: Center point for the indicator
    public func calculateIndicatorPosition(
        for bounds: CGRect,
        style: IndicatorStyle) -> CGPoint
    {
        switch style {
        case let .circle(diameter, position):
            let halfDiameter = diameter / 2
            switch position {
            case .topLeft:
                return CGPoint(
                    x: bounds.minX + halfDiameter,
                    y: bounds.minY + halfDiameter)
            case .topRight:
                return CGPoint(
                    x: bounds.maxX - halfDiameter,
                    y: bounds.minY + halfDiameter)
            case .bottomLeft:
                return CGPoint(
                    x: bounds.minX + halfDiameter,
                    y: bounds.maxY - halfDiameter)
            case .bottomRight:
                return CGPoint(
                    x: bounds.maxX - halfDiameter,
                    y: bounds.maxY - halfDiameter)
            }

        case .rectangle, .custom:
            return CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    // MARK: - Label Positioning

    /// Calculate optimal position for element label
    /// - Parameters:
    ///   - bounds: Element bounds
    ///   - containerSize: Size of the container
    ///   - labelSize: Size of the label
    ///   - indicatorStyle: Style of the indicator (affects label placement)
    /// - Returns: Center point for the label
    public func calculateLabelPosition(
        for bounds: CGRect,
        containerSize: CGSize,
        labelSize: CGSize = CGSize(width: 60, height: 20),
        indicatorStyle: IndicatorStyle) -> CGPoint
    {
        let spacing: CGFloat = 4
        let halfLabelHeight = labelSize.height / 2
        let halfLabelWidth = labelSize.width / 2

        if case let .circle(diameter, position) = indicatorStyle {
            let indicatorPos = self.calculateIndicatorPosition(for: bounds, style: indicatorStyle)

            switch position {
            case .topLeft:
                let rightX = indicatorPos.x + diameter / 2 + spacing + halfLabelWidth
                if rightX + halfLabelWidth <= containerSize.width {
                    return CGPoint(x: rightX, y: indicatorPos.y)
                }
                return CGPoint(x: indicatorPos.x, y: indicatorPos.y + diameter / 2 + spacing + halfLabelHeight)

            case .topRight:
                let leftX = indicatorPos.x - diameter / 2 - spacing - halfLabelWidth
                if leftX - halfLabelWidth >= 0 {
                    return CGPoint(x: leftX, y: indicatorPos.y)
                }
                return CGPoint(x: indicatorPos.x, y: indicatorPos.y + diameter / 2 + spacing + halfLabelHeight)

            case .bottomLeft, .bottomRight:
                return CGPoint(x: indicatorPos.x, y: indicatorPos.y - diameter / 2 - spacing - halfLabelHeight)
            }
        }

        let aboveY = bounds.minY - spacing - halfLabelHeight
        if aboveY - halfLabelHeight >= 0 {
            return CGPoint(x: bounds.midX, y: aboveY)
        }

        let belowY = bounds.maxY + spacing + halfLabelHeight
        if belowY + halfLabelHeight <= containerSize.height {
            return CGPoint(x: bounds.midX, y: belowY)
        }

        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    // MARK: - Bounds Calculations

    /// Calculate expanded bounds for hover effects
    /// - Parameters:
    ///   - bounds: Original element bounds
    ///   - expansion: Amount to expand in all directions
    /// - Returns: Expanded bounds
    public func expandedBounds(
        for bounds: CGRect,
        expansion: CGFloat = 2) -> CGRect
    {
        bounds.insetBy(dx: -expansion, dy: -expansion)
    }

    /// Calculate bounds for element group
    /// - Parameter elements: Array of elements to group
    /// - Returns: Bounding box containing all elements
    public func groupBounds(for elements: [VisualizableElement]) -> CGRect? {
        guard !elements.isEmpty else { return nil }

        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        for element in elements {
            minX = min(minX, element.bounds.minX)
            minY = min(minY, element.bounds.minY)
            maxX = max(maxX, element.bounds.maxX)
            maxY = max(maxY, element.bounds.maxY)
        }

        return CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY)
    }

    // MARK: - Overlap Detection

    /// Check if two elements overlap
    public func elementsOverlap(_ element1: VisualizableElement, _ element2: VisualizableElement) -> Bool {
        element1.bounds.intersects(element2.bounds)
    }
}
