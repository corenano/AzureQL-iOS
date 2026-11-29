import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var profiles: [ServerProfile] = []
    @Published var currentProfileID: String? = nil
    @Published var isLoggedIn: Bool = false
    @Published var loginError: String? = nil
    @Published var needsTwoFactor: Bool = false

    private(set) var api: APIClient? = nil

    private let profilesKey = "azureql.profiles"
    private let currentKey = "azureql.currentProfile"

    init() {
        loadProfiles()
        if let id = currentProfileID, let p = profiles.first(where: { $0.id == id }) {
            api = APIClient(profile: p)
            // A still-valid saved token means we are already logged in:
            // skip the login screen and avoid a fresh login alert.
            if api?.hasValidToken == true { isLoggedIn = true }
        }
    }

    var currentProfile: ServerProfile? {
        profiles.first { $0.id == currentProfileID }
    }

    func loadProfiles() {
        if let data = UserDefaults.standard.data(forKey: profilesKey),
           let decoded = try? JSONDecoder().decode([ServerProfile].self, from: data) {
            profiles = decoded
        }
        currentProfileID = UserDefaults.standard.string(forKey: currentKey)
        if currentProfileID == nil { currentProfileID = profiles.first?.id }
    }

    func saveProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: profilesKey)
        }
        UserDefaults.standard.set(currentProfileID, forKey: currentKey)
    }

    func addProfile(_ p: ServerProfile, password: String, clientSecret: String, certPassword: String) {
        profiles.append(p)
        if !password.isEmpty { KeychainStore.set(password, for: KeychainStore.passwordKey(p.id)) }
        if !clientSecret.isEmpty { KeychainStore.set(clientSecret, for: KeychainStore.secretKey(p.id)) }
        if !certPassword.isEmpty { KeychainStore.set(certPassword, for: KeychainStore.certPasswordKey(p.id)) }
        saveProfiles()
    }

    func updateProfile(_ p: ServerProfile, password: String?, clientSecret: String?, certPassword: String?) {
        if let idx = profiles.firstIndex(where: { $0.id == p.id }) {
            profiles[idx] = p
        }
        if let password, !password.isEmpty { KeychainStore.set(password, for: KeychainStore.passwordKey(p.id)) }
        if let clientSecret, !clientSecret.isEmpty { KeychainStore.set(clientSecret, for: KeychainStore.secretKey(p.id)) }
        if let certPassword, !certPassword.isEmpty { KeychainStore.set(certPassword, for: KeychainStore.certPasswordKey(p.id)) }
        saveProfiles()
        if p.id == currentProfileID { api?.updateProfile(p) }
    }

    func deleteProfile(_ p: ServerProfile) {
        profiles.removeAll { $0.id == p.id }
        KeychainStore.delete(KeychainStore.passwordKey(p.id))
        KeychainStore.delete(KeychainStore.secretKey(p.id))
        KeychainStore.delete(KeychainStore.certPasswordKey(p.id))
        KeychainStore.delete(KeychainStore.tokenKey(p.id))
        KeychainStore.delete(KeychainStore.tokenExpiryKey(p.id))
        TLSManager.shared.removeCert(profileID: p.id)
        TLSManager.shared.removeCA(profileID: p.id)
        if currentProfileID == p.id {
            currentProfileID = profiles.first?.id
            isLoggedIn = false
            api = currentProfile.map { APIClient(profile: $0) }
        }
        saveProfiles()
    }

    func switchTo(_ p: ServerProfile) async {
        if let old = api { await old.logout() }
        currentProfileID = p.id
        api = APIClient(profile: p)
        isLoggedIn = false
        needsTwoFactor = false
        saveProfiles()
        await attemptLogin()
    }

    /// Try to log in with stored credentials. Sets needsTwoFactor when the
    /// panel asks for a TOTP code.
    func attemptLogin(twoFactorCode: String? = nil) async {
        guard let p = currentProfile else { return }
        if api == nil { api = APIClient(profile: p) }
        guard let api else { return }
        // Keep the existing session when the saved token is still valid;
        // only perform a real login when there is none (or a 2FA code
        // was supplied). Requests re-login silently on a 401 anyway.
        if twoFactorCode == nil, api.hasValidToken {
            isLoggedIn = true
            needsTwoFactor = false
            loginError = nil
            return
        }
        loginError = nil
        do {
            switch p.authMode {
            case .password:
                guard let pwd = KeychainStore.get(KeychainStore.passwordKey(p.id)) else {
                    loginError = "未保存密码"
                    return
                }
                if let code = twoFactorCode, !code.isEmpty {
                    try await api.loginTwoFactor(password: pwd, code: code)
                } else {
                    try await api.login(password: pwd)
                }
            case .openAPI:
                // Trigger token fetch via a cheap call.
                _ = try await api.systemInfo()
            }
            isLoggedIn = true
            needsTwoFactor = false
        } catch APIError.twoFactorRequired {
            needsTwoFactor = true
            isLoggedIn = false
        } catch {
            loginError = error.localizedDescription
            isLoggedIn = false
        }
    }

    func logout() async {
        await api?.logout()
        isLoggedIn = false
        needsTwoFactor = false
    }
}
