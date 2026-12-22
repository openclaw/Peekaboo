import Darwin
import Foundation

struct RunningBundleMonitor {
    enum Status: Equatable {
        case current
        case replaced
        case missing
    }

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(at url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            self.device = info.st_dev
            self.inode = info.st_ino
        }
    }

    private struct BundleInfo: Decodable {
        let bundleIdentifier: String

        enum CodingKeys: String, CodingKey {
            case bundleIdentifier = "CFBundleIdentifier"
        }
    }

    let bundleURL: URL
    private let executableURL: URL?
    private let bundleIdentifier: String?
    private let originalIdentity: FileIdentity?

    init(bundleURL: URL, executableURL: URL?, bundleIdentifier: String?) {
        self.bundleURL = bundleURL
        self.executableURL = executableURL
        self.bundleIdentifier = bundleIdentifier
        self.originalIdentity = executableURL.flatMap { FileIdentity(at: $0) }
    }

    func status() -> Status {
        guard let originalIdentity = self.originalIdentity, let executableURL = self.executableURL else {
            return .current
        }
        guard let diskIdentity = FileIdentity(at: executableURL) else { return .missing }
        guard diskIdentity != originalIdentity else { return .current }

        let infoURL = self.bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let bundleIdentifier = self.bundleIdentifier,
              let data = try? Data(contentsOf: infoURL),
              let info = try? PropertyListDecoder().decode(BundleInfo.self, from: data),
              info.bundleIdentifier == bundleIdentifier
        else { return .missing }

        return .replaced
    }
}
