import Commander
import Foundation
import PeekabooCore

enum ObservationCommandSupport {
    static func areaCaptureRect(_ raw: String?) throws(ValidationError) -> CGRect {
        guard let region = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !region.isEmpty
        else {
            throw ValidationError("Region must be provided when using --mode area")
        }

        let values = region
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard values.count == 4,
              let x = Double(values[0]),
              let y = Double(values[1]),
              let width = Double(values[2]),
              let height = Double(values[3]),
              [x, y, width, height].allSatisfy(\.isFinite)
        else {
            throw ValidationError("Region must be x,y,width,height")
        }

        guard width > 0, height > 0 else {
            throw ValidationError("Region width and height must be greater than zero")
        }

        guard [x, y, width, height, x + width, y + height].allSatisfy({
            Int(exactly: $0.rounded(.towardZero)) != nil
        }) else {
            throw ValidationError("Region coordinates and dimensions must fit in a 64-bit integer.")
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static let supportedCaptureEngineValues: Set<String> = [
        "auto",
        "modern", "modern-only", "sckit", "sc", "screen-capture-kit", "sck",
        "classic", "cg", "legacy", "legacy-only", "false", "0", "no",
    ]

    static func isSupportedCaptureEngineValue(_ value: String) -> Bool {
        self.supportedCaptureEngineValues.contains(
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }

    static func validateCaptureEngineValue(_ value: String?) throws {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              !self.isSupportedCaptureEngineValue(value)
        else { return }

        throw ValidationError(
            "Invalid capture engine '\(value)'; expected auto, modern/sckit, or classic/cg"
        )
    }

    static func captureEnginePreference(cliValue: String?, configuredValue: String?) -> CaptureEnginePreference {
        let value = self.resolvedCaptureEngineValue(cliValue: cliValue, configuredValue: configuredValue)

        switch value {
        case "modern", "modern-only", "sckit", "sc", "screen-capture-kit", "sck":
            return .modern
        case "classic", "cg", "legacy", "legacy-only", "false", "0", "no":
            return .legacy
        default:
            return .auto
        }
    }

    static func resolvedCaptureEngineValue(cliValue: String?, configuredValue: String?) -> String? {
        for candidate in [cliValue, configuredValue] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    static func outputPath(
        path: String?,
        format: ImageFormat,
        defaultDirectory: String,
        defaultFileName: String
    ) -> String {
        if let path {
            return ObservationOutputPathResolver.resolve(
                path: path,
                format: format,
                defaultFileName: defaultFileName
            ).path
        }

        return (defaultDirectory as NSString).appendingPathComponent(defaultFileName)
    }
}
