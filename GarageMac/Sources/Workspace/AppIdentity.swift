import Foundation

enum AppIdentity {
  #if GARAGE_DEV || UI_CHECK
  static let name = "Garage Dev"
  static let directory = "Garage for Mac Dev"
  static let keychain = "com.sesh11.GarageMac.dev.connectors"
  #else
  static let name = "Garage"
  static let directory = "Garage for Mac"
  static let keychain = "com.sesh11.GarageMac.connectors"
  #endif
  static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.4"
}
