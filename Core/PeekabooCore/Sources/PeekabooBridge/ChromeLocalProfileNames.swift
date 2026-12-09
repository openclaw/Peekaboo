import Foundation
import PeekabooAutomationKit

/// Profile names that stable Google Chrome may append to an accessible window title.
///
/// Chromium's `AnnotateAccessibleWindowTitleForProfile` appends a profile name only when more
/// than one profile exists. The appended text is `profiles::GetAvatarNameForProfile`: the local
/// profile name (or its enterprise label), the Google account's given or full name,
/// "{account name} ({local name})", or the account email. Only those display strings are read
/// from `profile.info_cache` in Chrome's `Local State`; nothing else in the file is used, kept or
/// logged. A missing, unsafe, oversized, changing or malformed file yields no names, so the en dash
/// profile form is then rejected exactly as before.
enum ChromeLocalProfileNames {
    /// `Local State` is a few tens of kilobytes; this bounds an unexpected file.
    static let maximumLocalStateByteCount = 4 * 1024 * 1024

    static func localStateURL(homeDirectory: URL) -> URL {
        homeDirectory
            .appending(path: "Library/Application Support/Google/Chrome", directoryHint: .isDirectory)
            .appending(path: "Local State", directoryHint: .notDirectory)
    }

    /// Names for the current user's stable Chrome, or an empty set when they cannot be trusted.
    static func current(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        reader: StableRegularFileReader = .live) -> Set<String>
    {
        let url = Self.localStateURL(homeDirectory: homeDirectory)
        guard let data = try? reader.read(url, Self.maximumLocalStateByteCount) else { return [] }
        return Self.names(fromLocalState: data)
    }

    /// Every display name Chrome may append for one of its profiles. Empty when fewer than two
    /// profiles exist, because Chromium adds no profile decoration then.
    static func names(fromLocalState data: Data) -> Set<String> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let infoCache = profile["info_cache"] as? [String: Any],
              infoCache.count > 1
        else { return [] }
        var names: Set<String> = []
        for case let entry as [String: Any] in infoCache.values {
            let local = Self.firstNonEmpty(entry, keys: ["enterprise_label", "name"])
            let account = Self.firstNonEmpty(entry, keys: ["gaia_given_name", "gaia_name"])
            let email = Self.firstNonEmpty(entry, keys: ["user_name"])
            for name in [local, account, email] {
                if let name {
                    names.insert(name)
                }
            }
            if let local, let account {
                names.insert("\(account) (\(local))")
            }
        }
        return names
    }

    private static func firstNonEmpty(_ entry: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = (entry[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty
            {
                return value
            }
        }
        return nil
    }
}
