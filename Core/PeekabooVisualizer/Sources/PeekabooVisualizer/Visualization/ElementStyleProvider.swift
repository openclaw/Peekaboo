import CoreGraphics
import Foundation
import PeekabooFoundation

// MARK: - Style Provider Protocol

/// Protocol for providing visual styles for elements
@MainActor
public protocol ElementStyleProvider: Sendable {
    /// Get style for an element in a given state
    func style(for category: ElementCategory, state: ElementVisualizationState) -> ElementStyle

    /// Get indicator style for the visualization
    var indicatorStyle: IndicatorStyle {
        get
    }

    /// Whether to show labels
    var showsLabels: Bool { get }

    /// Whether to show hover effects
    var supportsHoverState: Bool { get }
}

/// Style for element indicators
public enum IndicatorStyle: Sendable {
    /// Circle indicator in corner (Inspector style)
    case circle(diameter: Double, position: CornerPosition)

    /// Rectangle overlay (Annotation style)
    case rectangle

    /// Custom shape
    case custom

    public enum CornerPosition: Sendable {
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }
}

// MARK: - Default Color Provider

/// Standard Peekaboo color palette
public enum PeekabooColorPalette {
    /// Blue - #007AFF (Buttons, Links, Menus)
    public static let interactive = CGColor(red: 0, green: 0.48, blue: 1.0, alpha: 1.0)

    /// Green - #34C759 (Text Fields, Text Areas)
    public static let input = CGColor(red: 0.204, green: 0.78, blue: 0.349, alpha: 1.0)

    /// Gray - #8E8E93 (Controls, Sliders, Checkboxes)
    public static let control = CGColor(red: 0.557, green: 0.557, blue: 0.576, alpha: 1.0)

    /// Orange - #FF9500 (Default, Other elements)
    public static let `default` = CGColor(red: 1.0, green: 0.584, blue: 0, alpha: 1.0)

    /// Get color for element category
    public static func color(for category: ElementCategory) -> CGColor {
        switch category {
        case .button, .link, .menu:
            self.interactive
        case .textInput:
            self.input
        case .checkbox, .radioButton, .slider:
            self.control
        case .image, .container, .text, .custom:
            self.default
        }
    }
}
