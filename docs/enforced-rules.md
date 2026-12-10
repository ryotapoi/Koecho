# 機械で強制している規則

繰り返したミスから作った規則と、それを強制しているものの対応表。規則を足したら、この表にも足す。ミスが起こりえなくなった規則は消す。

| 規則 | 強制しているもの |
| --- | --- |
| UI 文字列を変える変更は、Xcode が書き出す `Koecho/Localizable.xcstrings` の更新を同じ commit に含め、日本語訳を揃え、stale のキーを残さない。訳さない文字列は `shouldTranslate: false` にする。 | `scripts/verify.py build` と `scripts/verify.py strings`（[Xcode 操作](xcode.md) の通常 build に含む） |
| 変更の種類から gate を選ばず、helper の回帰テスト（`scripts/` と `.agents/skills/verify-koecho/scripts`）・build と文字列検査・Package tests・App tests をすべて通す。`KoechoPlatform` の入力パネル状態機械などは App tests でしか検証されない。 | `scripts/verify.py check` |
| 撮影用ヘルパーは、所有を照合した専用 PID だけを対象に、AX の窓一覧・常駐メニューの列挙と窓を開く操作を提供する。 | [verify-koecho の UI ヘルパー](../.agents/skills/verify-koecho/scripts/ui.py) と [macOS 操作](../.agents/skills/verify-koecho/scripts/ui.swift) |
| Swift の警告を残さない（差分 build では既存の警告が再表示されず埋もれる）。 | Debug の `SWIFT_TREAT_WARNINGS_AS_ERRORS`（`Koecho.xcodeproj`）と `Packages/KoechoKit/Package.swift` の `treatAllWarnings(as: .error)` |
| `KoechoCore` は Foundation・CoreFoundation・Observation・os・Synchronization だけを import する。どの module も `@_exported import` しない（[ADR 0033](../decisions/0033-core-platform-module-boundaries.md)）。 | `scripts/verify.py check` の `module-boundaries` |
| テストは `UserDefaults.standard` に設定を書かない。 | `Settings(defaults:)` に既定値が無く、`AppState` は `Settings` を受け取る init だけを持つ（`Settings()` と `AppState()` は compile エラー） |
