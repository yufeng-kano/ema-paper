import Foundation

/// The deployment's values, read from Info.plist, which the xcconfig fills
/// (docs/ios.md § Configuration). Nothing about a deployment is in Swift code.
struct AppConfig: Sendable {
    let apiURL: URL
    /// Where the privacy policy and the terms are.
    let webURL: URL
    let redirectURI: String
    /// The deployment signs in with Apple as this bundle (docs/ios.md § Signing in).
    let signInWithApple: Bool
    /// The deployment's Google OAuth client of type iOS, nil when it has none.
    let googleClientID: String?

    init(apiURL: URL, webURL: URL, redirectURI: String, signInWithApple: Bool = false, googleClientID: String? = nil) {
        self.apiURL = apiURL
        self.webURL = webURL
        self.redirectURI = redirectURI
        self.signInWithApple = signInWithApple
        self.googleClientID = googleClientID
    }

    init(bundle: Bundle) {
        guard
            let api = bundle.object(forInfoDictionaryKey: "EMAApiURL") as? String,
            let apiURL = URL(string: api), apiURL.host() != nil,
            let web = bundle.object(forInfoDictionaryKey: "EMAWebURL") as? String,
            let webURL = URL(string: web), webURL.host() != nil,
            let redirect = bundle.object(forInfoDictionaryKey: "EMAOAuthRedirectURI") as? String,
            URL(string: redirect)?.scheme != nil
        else {
            fatalError("Config/App.xcconfig must set EMA_API_URL, EMA_WEB_URL and EMA_OAUTH_REDIRECT_URI")
        }
        let google = (bundle.object(forInfoDictionaryKey: "EMAGoogleIOSClientID") as? String) ?? ""
        self.init(
            apiURL: apiURL,
            webURL: webURL,
            redirectURI: redirect,
            signInWithApple: (bundle.object(forInfoDictionaryKey: "EMASignInWithApple") as? String) == "YES",
            googleClientID: google.isEmpty ? nil : google
        )
    }
}
