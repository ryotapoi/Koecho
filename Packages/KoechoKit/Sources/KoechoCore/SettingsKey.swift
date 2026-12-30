public enum SettingsKey: String, CaseIterable, Hashable, Sendable {
  case scripts
  case autoRunScriptId
  case autoRunShortcut
  case scriptTimeout
  case replacementRules
  case replacementAllShortcut
  case replacementShortcut
  case nextReplacementCandidateShortcut
  case previousReplacementCandidateShortcut
  case isAutoReplacementEnabled
  case nextLanguageShortcut
  case voiceInputShortcut
  case pasteDelay
  case pinsApplicationAtInputStart
  case isHistoryEnabled
  case historyMaxCount
  case historyRetentionDays
  case hotkeyConfig
  case isVolumeDuckingEnabled
  case volumeDuckingLevel
  case voiceInputMode
  case speechAnalyzerLocale
  case japaneseRecognizer
  case audioInputDeviceUID
  case audioInputDeviceName
  case builtinScriptsRegistered
}
