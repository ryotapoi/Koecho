# 機械で強制している規則

繰り返したミスから作った規則と、それを強制しているものの対応表。規則を足したら、この表にも足す。ミスが起こりえなくなった規則は消す。

| 規則 | 強制しているもの |
| --- | --- |
| UI 文字列を変える変更は、Xcode が書き出す `Koecho/Localizable.xcstrings` の更新を同じ commit に含め、日本語訳を揃え、stale のキーを残さない。訳さない文字列は `shouldTranslate: false` にする。 | `scripts/verify.py build` と `scripts/verify.py strings`（`scripts/verify.py check` に含む） |
| code・test・設定・helper を変えたら、変更の種類から gate を選ばず全段を通す（選んだ gate だけでは通ってしまう変更があった）。 | `scripts/verify.py check` |
| 追跡対象の Markdown にある相対リンクは実在するパスを指す。リンク先が Markdown で見出しを指定する場合は、その見出しも実在する。 | `scripts/verify.py check` の `docs-links` |
| 撮影用ヘルパーは、所有を照合した専用 PID だけを対象に、AX の窓一覧・常駐メニューの列挙と窓を開く操作を提供する。 | [verify-koecho の UI ヘルパー](../.agents/skills/verify-koecho/scripts/ui.py) と [macOS 操作](../.agents/skills/verify-koecho/scripts/ui.swift) |
| Swift の警告を残さない（差分 build では既存の警告が再表示されず埋もれる）。 | Debug の `SWIFT_TREAT_WARNINGS_AS_ERRORS`（`Koecho.xcodeproj`）と `Packages/KoechoKit/Package.swift` の `treatAllWarnings(as: .error)` |
| Koecho アプリの Debug と Release は別の bundle ID を使う。ID を比較できない場合も検査に失敗する。 | `scripts/verify.py check` の `debug-id` |
| コードと文書で ADR の番号付きラベルと番号付きパスを使わない。ADR の新設と別パスへの差し替えを禁止し、一覧は削減のみ更新できる。 | `scripts/verify.py check` の `adr-references`。参照は現存・廃止・未採番の番号を同じ構文で検出する。番号なしのディレクトリ案内は使える。`backlog/` と [管理一覧](../scripts/testdata/adr-files.golden) は参照走査の対象外で、管理一覧は実ファイルと照合する。 |
| 追跡対象の Swift・Python・shell・TLA はファイルごとのコメント行数の上限を守る。Swift・Python・shell の上限は実数に揃える。TLA は上限以内なら通る。許容するコメントは [検証手順](verification.md#コメント行数の上限を更新する) に従う。 | `scripts/verify.py check` の [`comment-budget`](verification.md#コメント行数の上限を更新する) |
| `KoechoCore` は Foundation・CoreFoundation・Observation・os・Synchronization だけを import する。どの module も `@_exported import` しない。 | `scripts/verify.py check` の `module-boundaries` |
| 設定は注入し、通常の設定と窓枠の自動保存はアプリの組み立て箇所で扱う。製品コードの保存先は実行時の bundle ID から導く。 | コンパイラは `Settings(defaults:)` と `AppState(settings:)` の引数を要求する。`scripts/verify.py check` の `source-rules`（SR1）は製品とテストで `UserDefaults.standard`、引数の既定値や呼び出しの引数の `.standard`、`setFrameAutosaveName` を検査し、製品では固定の `com.ryotapoi` リテラルも検査する。例外は `Koecho/KoechoApp.swift`、`Koecho/HostedTestDefaults.swift` と `LoggerSubsystem.swift` のサブシステム名リテラル。テストでは `UserDefaults(suiteName:)` も禁じ、`TemporaryDefaultsSuite` で開かせる。 |
| 入力パネルとメニューバーのパネル操作では、`.disabled` に `InputPanelState.AvailableActions` のメンバーを直接渡す。スクリプトは対象 ID に対応する操作のメンバーを使う。 | `scripts/verify.py check` の `source-rules`（SR5）。対象は `Koecho/InputPanel*.swift`、`PromptInputView.swift`、`MenuBarContent.swift`、`RecognitionLanguageMenu.swift`。履歴のコピーは対象外。 |
| Package 製品コードでは、規則に列挙した UI 用プロパティに文字列リテラルや補間文字列を直接代入しない。アプリでは `Text`・`Label` などのローカライズキーの固定部分に非 Latin の文字を含めない。記号・数字・補間式や、`verbatim`・画像名などのキー以外の引数は対象外。 | `scripts/verify.py check` の `source-rules`（SR7）。対象とするプロパティ名・キーの呼び出しは [規則](../scripts/source_rules/LocalizationRule.swift) に列挙する。 |
| View の行の Binding は ID で値を引き直す。投影値への添字アクセスと、`Binding(get:set:)` の getter 内の添字アクセスを禁じる。 | `scripts/verify.py check` の `source-rules`（SR6）。対象は `Koecho/` の View 宣言内。 |
| 状態を持つ型の async 関数・Task では、await 後の自身のプロパティ代入を 所有者またはトークンの `applyIfCurrent` の同期 closure 内に置く。 | `scripts/verify.py check` の `source-rules`（SR9）。アプリと Package の製品コードを対象に、既存箇所を [ratchet](../scripts/testdata/async-ownership.golden) で制限する。 |
| アプリと Package の製品 Swift では、設定窓に `Settings` scene、入力欄に `TextEditor` や swizzling、音声認識に `startDictation` の selector を使わない。レベル計測の `AudioInputLevelMonitor.swift` では `installTap` を呼び出さない。 | `scripts/verify.py check` の `source-rules`（SR8a・SR8a-install-tap）。対象とする構文は [規則](../scripts/source_rules/RejectedImplementationRules.swift) に列挙する。 |
| `ShortcutKeyRecorder.swift` では `performKeyEquivalent` を使い、`addLocalMonitorForEvents` と `onKeyPress` を使わない。`OutputVolumeDucker.swift` では `AudioDeviceManager` を参照しない。`ScriptManagementView.swift` では `.onMove` を使い、`reorderContainer` と `.reorderable` を使わない。時刻の管理は `HotkeyService` に置き、`ModifierTapDetector.swift` では `Timer`、`DispatchQueue`、`Task` を使わない。 | `scripts/verify.py check` の `source-rules`（SR8b）。対象ファイルごとの [規則](../scripts/source_rules/RejectedImplementationRules.swift) が参照を検査する。 |
| Swift の `@unchecked Sendable`、`nonisolated(unsafe)`、`@preconcurrency` の増減をレビューする。 | `scripts/human-review.sh <previous tag>`（SR10）。アプリ・Package の製品とテストコードの構文上の出現を種類別に数える。 |
| 製品 Swift で表示用バッファの `textStorage` を参照できるのは `Koecho/VoiceInputTextView.swift` だけとする。置換の格納座標は `ReplacementMatch` の初期化と `nsRange()` に閉じる。 | `scripts/verify.py check` の `source-rules`（SR11）。読み取りを含む `textStorage` の識別子参照と、格納座標の参照を検査する。文字列による KVC、`VoiceInputTextView` が外へ渡した storage の利用、`insertText` などの `NSTextView` API は検査対象外。 |
