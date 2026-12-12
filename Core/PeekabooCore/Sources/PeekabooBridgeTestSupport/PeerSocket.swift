import Darwin
import Foundation

enum PeerSocket {
    nonisolated static func bindAndListen(descriptor: Int32, socketPath: String, backlog: Int32) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout.size(ofValue: address))
        let copied = socketPath.withCString { source in
            strlcpy(&address.sun_path.0, source, MemoryLayout.size(ofValue: address.sun_path))
        }
        guard copied < MemoryLayout.size(ofValue: address.sun_path) else {
            throw POSIXError(.ENAMETOOLONG)
        }

        let length = socklen_t(MemoryLayout.size(ofValue: address))
        let bindResult = withUnsafePointer(to: &address) { pointer in
            Darwin.bind(descriptor, UnsafePointer<sockaddr>(OpaquePointer(pointer)), length)
        }
        guard bindResult == 0,
              listen(descriptor, backlog) == 0,
              Self.makeNonblocking(descriptor)
        else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    nonisolated static func makeNonblocking(_ descriptor: Int32) -> Bool {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0 else { return false }
        return fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0
    }
}
