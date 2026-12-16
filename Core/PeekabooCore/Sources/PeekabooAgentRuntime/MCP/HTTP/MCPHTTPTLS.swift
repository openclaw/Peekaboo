import Foundation
import NIOSSL

/// A validated server TLS context. The private key and context stay inside the runtime.
public struct MCPHTTPTLS: Sendable {
    let context: NIOSSLContext

    public enum LoadError: LocalizedError {
        case required
        case incompletePair
        case invalidCertificate
        case invalidPrivateKey
        case invalidIdentity

        public var errorDescription: String? {
            switch self {
            case .required:
                "Non-loopback HTTP requires TLS. Set PEEKABOO_MCP_HTTP_TLS_CERT and PEEKABOO_MCP_HTTP_TLS_KEY."
            case .incompletePair:
                "Set both PEEKABOO_MCP_HTTP_TLS_CERT and PEEKABOO_MCP_HTTP_TLS_KEY to nonempty PEM file paths."
            case .invalidCertificate:
                "Cannot load a nonempty PEM certificate chain from PEEKABOO_MCP_HTTP_TLS_CERT."
            case .invalidPrivateKey:
                "Cannot load an unencrypted PEM private key from PEEKABOO_MCP_HTTP_TLS_KEY."
            case .invalidIdentity:
                "Cannot create a TLS server identity. Check that the PEM certificate and private key match."
            }
        }
    }

    public static func load(
        for configuration: MCPHTTPConfiguration,
        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> MCPHTTPTLS?
    {
        let cert = environment["PEEKABOO_MCP_HTTP_TLS_CERT"]
        let key = environment["PEEKABOO_MCP_HTTP_TLS_KEY"]
        if cert == nil, key == nil {
            guard configuration.isLoopback else { throw LoadError.required }
            return nil
        }
        guard let cert, !cert.isEmpty, let key, !key.isEmpty else { throw LoadError.incompletePair }

        let certificates: [NIOSSLCertificate]
        do {
            certificates = try NIOSSLCertificate.fromPEMFile(cert)
            guard !certificates.isEmpty else { throw LoadError.invalidCertificate }
        } catch {
            throw LoadError.invalidCertificate
        }

        let privateKey: NIOSSLPrivateKey
        do {
            // A server must never prompt for a passphrase on stdin.
            let refusePrompt: NIOSSLPassphraseCallback<[UInt8]> = { _ in throw LoadError.invalidPrivateKey }
            privateKey = try NIOSSLPrivateKey(file: key, format: .pem, passphraseCallback: refusePrompt)
        } catch {
            throw LoadError.invalidPrivateKey
        }

        do {
            let tls = TLSConfiguration.makeServerConfiguration(
                certificateChain: certificates.map { .certificate($0) },
                privateKey: .privateKey(privateKey))
            return try MCPHTTPTLS(context: NIOSSLContext(configuration: tls))
        } catch {
            throw LoadError.invalidIdentity
        }
    }
}
