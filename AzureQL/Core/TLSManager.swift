import Foundation
import Security

/// Holds TLS material for mTLS (client identity) and private CA trust.
/// Material is imported from user-picked files and kept in the app sandbox
/// (Documents/TLS/<profileID>/). Passwords for .p12 live in Keychain.
final class TLSManager {
    static let shared = TLSManager()
    private init() {}

    private func dir(for profileID: String) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("TLS/\(profileID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func certURL(for profileID: String) -> URL { dir(for: profileID).appendingPathComponent("client.p12") }
    func caURL(for profileID: String) -> URL { dir(for: profileID).appendingPathComponent("ca.der") }

    func importCert(data: Data, profileID: String) throws {
        try data.write(to: certURL(for: profileID))
    }

    func importCA(data: Data, profileID: String) throws {
        // Accept DER directly, or PEM (strip headers and base64-decode).
        if let text = String(data: data, encoding: .utf8), text.contains("BEGIN CERTIFICATE") {
            let b64 = text
                .components(separatedBy: .newlines)
                .filter { !$0.contains("CERTIFICATE") && !$0.isEmpty }
                .joined()
            if let der = Data(base64Encoded: b64) {
                try der.write(to: caURL(for: profileID))
                return
            }
        }
        try data.write(to: caURL(for: profileID))
    }

    func removeCert(profileID: String) { try? FileManager.default.removeItem(at: certURL(for: profileID)) }
    func removeCA(profileID: String) { try? FileManager.default.removeItem(at: caURL(for: profileID)) }

    /// Load the client identity from the stored .p12 using the Keychain password.
    func identity(for profileID: String, password: String) -> SecIdentity? {
        guard let data = try? Data(contentsOf: certURL(for: profileID)) else { return nil }
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let arr = items as? [[String: Any]], let first = arr.first else { return nil }
        guard let identity = first[kSecImportItemIdentity as String] else { return nil }
        return (identity as! SecIdentity)
    }

    /// Load the private CA certificate.
    func caCertificate(for profileID: String) -> SecCertificate? {
        guard let data = try? Data(contentsOf: caURL(for: profileID)) else { return nil }
        return SecCertificateCreateWithData(nil, data as CFData)
    }

    /// Validate a .p12 + password pair without persisting.
    static func validatePKCS12(data: Data, password: String) -> Bool {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        return status == errSecSuccess
    }
}

/// URLSession delegate that answers TLS challenges with the profile's
/// client identity (mTLS) and private-CA trust evaluation.
final class TLSDelegate: NSObject, URLSessionDelegate {
    var profileID: String = ""
    var useMTLS: Bool = false
    var usePrivateCA: Bool = false
    var certPassword: String = ""

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodClientCertificate {
            if useMTLS, let identity = TLSManager.shared.identity(for: profileID, password: certPassword) {
                let credential = URLCredential(identity: identity, certificates: nil, persistence: .forSession)
                completionHandler(.useCredential, credential)
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
            return
        }
        if method == NSURLAuthenticationMethodServerTrust {
            guard usePrivateCA, let trust = challenge.protectionSpace.serverTrust,
                  let ca = TLSManager.shared.caCertificate(for: profileID) else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            // Trust only certificates chaining to our private CA.
            SecTrustSetAnchorCertificates(trust, [ca] as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
            var error: CFError?
            if SecTrustEvaluateWithError(trust, &error) {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }
}
