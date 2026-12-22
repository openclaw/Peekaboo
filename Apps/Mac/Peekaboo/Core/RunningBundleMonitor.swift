import Darwin
import Foundation
import Security

struct RunningBundleMonitor {
    enum Status: Equatable {
        case current
        case replaced
        case missing
        case untrusted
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

    let bundleURL: URL
    private let executableURL: URL?
    private let isTrustedReplacement: (URL) -> Bool
    private let originalIdentity: FileIdentity?

    init(bundleURL: URL, executableURL: URL?, isTrustedReplacement: @escaping (URL) -> Bool) {
        self.bundleURL = bundleURL
        self.executableURL = executableURL
        self.isTrustedReplacement = isTrustedReplacement
        self.originalIdentity = executableURL.flatMap { FileIdentity(at: $0) }
    }

    init(bundleURL: URL, executableURL: URL?) {
        let requirement = BundleSigningRequirement(bundleURL: bundleURL)
        self.init(bundleURL: bundleURL, executableURL: executableURL) { url in
            requirement?.isSatisfied(by: url) ?? false
        }
    }

    func status() -> Status {
        guard let originalIdentity = self.originalIdentity, let executableURL = self.executableURL else {
            return .current
        }
        guard let diskIdentity = FileIdentity(at: executableURL) else { return .missing }
        guard diskIdentity != originalIdentity else { return .current }
        return self.isTrustedReplacement(self.bundleURL) ? .replaced : .untrusted
    }
}

struct BundleSigningRequirement {
    private let requirement: SecRequirement

    init?(bundleURL: URL) {
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement
        else { return nil }
        self.requirement = requirement
    }

    func isSatisfied(by bundleURL: URL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(staticCode, flags, self.requirement) == errSecSuccess
    }
}
