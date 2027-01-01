import Foundation

/// SpeechAnalyzer APIs report locales in differing identifier string forms
/// (`-` vs `_`, with or without script), so comparisons go through a
/// normalized `languageCode-script-region` key instead of raw identifiers.
public enum SpeechLocale {
  public static let haasJapanese = "ja-JP-x-haas"

  public static func normalizationKey(_ locale: Locale) -> String {
    let lang = locale.language.languageCode?.identifier ?? ""
    let script = locale.language.script?.identifier ?? ""
    let region = locale.language.region?.identifier ?? ""
    return "\(lang)-\(script)-\(region)"
  }

  public static func normalizationKey(_ identifier: String) -> String {
    identifier == haasJapanese ? haasJapanese : normalizationKey(Locale(identifier: identifier))
  }
}
