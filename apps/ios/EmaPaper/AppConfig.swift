import Foundation

/// The deployment's values, read from Info.plist, which the xcconfig fills
/// (docs/ios.md § Configuration). Nothing about a deployment is in Swift code.
struct AppConfig: Sendable {
    let apiURL: URL
    let redirectURI: String

    init(apiURL: URL, redirectURI: String) {
        self.apiURL = apiURL
        self.redirectURI = redirectURI
    }

    init(bundle: Bundle) {
        guard
            let api = bundle.object(forInfoDictionaryKey: "EMAApiURL") as? String,
            let apiURL = URL(string: api), apiURL.host() != nil,
            let redirect = bundle.object(forInfoDictionaryKey: "EMAOAuthRedirectURI") as? String,
            URL(string: redirect)?.scheme != nil
        else {
            fatalError("Config/App.xcconfig must set EMA_API_URL and EMA_OAUTH_REDIRECT_URI")
        }
        self.init(apiURL: apiURL, redirectURI: redirect)
    }
}
