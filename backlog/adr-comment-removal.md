# ADR とコメントを仕組みに置き換え、繰り返すミスを止める設計

Koecho の ADR（`decisions/`）とコードコメントを最終的になくし、agent が繰り返したミスを仕組みで止めるための設計である。目的は、agent が読んで動く自然言語（守られたかを機械で確かめられないもの）を減らすことにある。ADR やコメントの中身を `docs/` など別の文書へ移すことは、目的の達成に数えない。

`backlog/backlog.md` のタスクが、この文書の節（「案 0」「横断 A〜E」「環境」「計画」など）と ID（R01、M01、SR1 など）を参照する。最後の段を終えたら、関連するタスクと一緒にこの文書を消す。

見本は Markhop の同じ設計（`git -C ~/Sources/ryotapoi/Markhop show 365bbbd:backlog/adr-comment-removal.md`）。節立てと横断 A〜E の枠は借りたが、中身は Koecho で確かめた事実から決めた。

## 利用者の決定

2026-12-16 に利用者が決めた。

1. **Debug 構成の bundle ID を `com.ryotapoi.Koecho.Debug`（表示名 `Koecho Debug`）に分ける**。初回にマイク・アクセシビリティ・入力監視の許可を出し直す。許可がその後の再ビルドでも続くことを条件にした（「一度許可しておけば、それ以降も許可されるのかな」）。続くことは、本人確認のタスクで確かめる。
2. **ADR は全部消すことを目標にする**。段階を踏んで消してよい。消しにくいものは、理由を付けて残してよい。
3. **TLA のコメントは、無理に減らさない**（「形式検証のためにできなくなるまでコメントを減らす必要はないんだけど、減る分には助かる」）。上限は増やさないためだけに使い、減らす目標は置かない。
4. **版の分け方は設計者に任せる**。途中の版で、それぞれ署名・公証をするとは限らない（「どうせある程度進んだところで作業する」）。

## 確かめた事実

設計の案はすべて提案で、効果は推測である。以下は 2026-12-16 に `main` の `a9ca0dc` で確かめた。「自分で確かめた」は設計者がコマンドやコードで直接見たもの、「調査」は作業を引き継がない subagent が数えたもので、独立した見直しはしていない。

### 構造と道具（自分で確かめた）

- **target と module**: Xcode の `Koecho`（アプリ）、`KoechoTests`（hosted test）、`KoechoUITests` と、SwiftPM の `Packages/KoechoKit`（`KoechoCore`、`KoechoPlatform`）。Swift の追跡ファイルは 171、計 30,606 行。`Package.swift` は `swift-tools-version: 6.2`。
- **CI は無い**。`.github/` は `FUNDING.yml` だけ。git hook も無い（`.git/hooks` は sample だけ。`core.hooksPath` は `.git/config` にあるが、既定と同じ `.git/hooks` を指す）。gate は `scripts/verify.py check` の 1 本で、helper のテスト 2 組、`module-boundaries`（正規表現）、`build`（文字列 catalog の検査を含む）、`package-tests`、`app-tests` を順に走らせる。
- **lint は無い**。SwiftLint・SwiftFormat は入っていない。`.claude/hooks/swift-format.sh` が Claude の Write/Edit の後に `swift-format --in-place` を走らせるだけで、Codex のセッションでは走らない。
- **警告**: Debug の `SWIFT_TREAT_WARNINGS_AS_ERRORS` と `Package.swift` の `treatAllWarnings(as: .error)` で、すでにエラーにしている（`docs/enforced-rules.md`）。
- **SwiftSyntax**: Xcode 27.3 の toolchain の `usr/lib/swift/host` にある `SwiftSyntax`・`SwiftParser` を `swiftc -I $H -L $H -lSwiftSyntax -lSwiftParser -Xlinker -rpath -Xlinker $H` で link し、`InputPanelController.swift` の `setFrameAutosaveName` の呼び出し 1 件を構文木で数えられた。`Foundation` を明示して import する必要がある。
- **Xcode**: `xcode-select -p` は `/Applications/Xcode-27.3.0.app`、`xcodebuild -version` は `Xcode 27.3`（27C47）。`/Applications/Xcode.app` はその symlink。`.xcode-version` は無く、`verify.py` の `run_logged` は `DEVELOPER_DIR` と `xcode-select -p` を `command-result.json` に記録するだけで、版を比べない。`docs/xcode.md` は「通常は現在の `xcode-select`、Beta が必要な run だけ `DEVELOPER_DIR`」と定める。
- **bundle ID**: `project.pbxproj` にあるのは `com.ryotapoi.Koecho`（アプリの Debug と Release）、`com.ryotapoi.KoechoTests`、`com.ryotapoi.KoechoUITests` の 3 つ。ただし検証用の別 ID はすでにある。`.agents/skills/verify-koecho/scripts/session.py:20-22` が build 設定の上書きで `com.ryotapoi.Koecho.Verification`（表示名 `Koecho Verification`、Developer ID の固定証明書、固定の出力 path）を作り、`scripts/verify.py:220` の `history-ui-tests` が `com.ryotapoi.Koecho.HistoryUITest` を作る。普段使いと同じ `com.ryotapoi.Koecho` で動くのは、Xcode の Run（Cmd+R、MCP の `RunProject`）と、hosted test の host（Debug の `Koecho.app`）である。署名は Debug が Apple Development（team 2KN9YF63K5）、Release が Developer ID（5AGP9L4RNN）。
- **Sandbox**: `ENABLE_APP_SANDBOX = NO`、entitlement はマイクだけ。したがって bundle ID で自動的に分かれるのは UserDefaults の domain と TCC の許可だけで、ファイルの保存先はコードが bundle ID から導くときだけ分かれる。履歴の保存先は `KoechoApp.makeInitialHistoryStore` が `Bundle.main.bundleIdentifier` から導く（`Koecho/KoechoApp.swift:67-86`）。
- **普段の domain に触れる残りの経路**: `UserDefaults.standard` を名指しするのは `Koecho/InputPanelController.swift:95`（`NSWindow Frame InputPanel` の読み取り）と `Koecho/KoechoApp.swift:52`（composition root の既定引数）の 2 か所。`InputPanelController.swift:94` の `setFrameAutosaveName("InputPanel")` は、hosted test でも host の domain（今は普段使いと同じ `com.ryotapoi.Koecho`）に窓枠を書きうる。
- **同じ働きの判定の作り分け**: 確定時自動実行のメニューは中身を `AutoRunScriptMenuContent` で共有しているが、無効にする条件はメニューバー（`Koecho/MenuBarContent.swift:29`、`canSelectAutoScript` を見る）と入力パネル（`Koecho/InputPanelToolbar.swift:180`、`isRunningScript || isProcessingConfirmation()`）で別々に書かれている。
- **モデルとコードのずれ**: `specs/input-panel/InputPanel.tla` のコメントが Swift の入口として挙げる `finalizeVoiceInput`、`suspendInput`、`finishSuspension`、`dismissAsEmptyConfirm` は、今の Swift のどこにも無い（`grep` で 0 件）。
- **ADR とコードのずれ**: ADR 0030 は「Package tools version は 6.0 を維持する」と書くが、`Package.swift` は 6.2。
- **終了処理**: `NSApplicationDelegate`、`applicationShouldTerminate`、`applicationWillTerminate` は無い。

### 検査の所要時間（自分で測った）

M4 Pro（14 コア）で、ほかの build・test を重ねずに測った。

| 検査 | 所要時間 | 測り方 |
| --- | ---: | --- |
| `scripts/verify.py check` 全体 | 134 秒 | 2026-12-16、run `design-timing-20261216` を `time` で測った |
| うち `build`（xcodebuild 部分） | 38 秒 | 同じ run の `result.json`。文字列 catalog の検査と helper のテストは合わせて数秒 |
| うち `package-tests` | 29 秒 | 同上 |
| うち `app-tests` | 64 秒 | 同上。過去の成功 10 回の中央値は 66 秒 |
| 差分 build だけ | 中央値 5 秒 | `.tmp/verification/cli` の過去の成功 10 回 |
| `history-ui-tests` | build 13 秒 + test 48 秒（中央値） | 過去の成功 3 回・6 回。実行中はデスクトップを操作する |
| `formal`（記録と一致） | 0.009〜0.012 秒 | 2026-12-17、実入力で `check` の `formal` 段の所要時間を 3 回測った。各 `result.json` に「通した入力と同じ」を確認 |
| `debug-id` | 4.0〜5.5 ms（中央値 4.3 ms） | 2026-12-17、実際の `project.pbxproj` で段単独を 10 回。`plutil` の変換から判定までを `time.perf_counter` で測った |
| `surfaces` | 2.066〜2.282 秒（中央値 2.090 秒） | 2026-12-17、Xcode 27.3 で実入力を使い、更新せず段単独を直列に 3 回実行。`plutil`、SwiftPM のマニフェスト評価、環境を取得するプログラムのコンパイル・実行、golden の比較までを `time.monotonic` で測った |
| `source-rules`（製品規則 0 件） | 0.785〜0.800 秒（中央値 0.786 秒） | 2026-12-17、Xcode 27.3 で段単独を直列に 3 回。各回で `swiftc` の解決、コンパイル、runner の実行を含む段全体を `time.monotonic` で測った |
| `docs-links` | 0.035 秒 | 2026-12-17、run `v222-docs-links-revision1` の `result.json`。追跡対象の Markdown を列挙し、相対リンクと見出しを照合した（0 件） |
| `comment-budget` | 0.455 秒 | 2026-12-17、Xcode 27.3 の run `v222cb-orch3-gate1` で 1 回測定。追跡対象 208 ファイルの列挙・計数・上限照合を含む。共有 runner のコンパイル 2.443 秒は `source-rules` 段に含まれる |
| TLC（`specs/input-panel/verify.py` 全件、既定の `-Xmx3g`） | 1,477 秒 | 2026-12-17、run `formal-default-heap-defaults` を `time` で 1 回測った。Java オプションや `TLAPLUS_JAR` の上書きなしで、正常検査 5 件・違反検出 86 件・到達確認 83 件が期待どおりに終了 |
| TLC（旧既定の `-Xmx1200m`） | 12 分 38 秒で失敗 | 2026-12-16、最初のケース `panel-two-rounds` が `OutOfMemoryError` で停止。12-08 の 3 回も同じ失敗。12-05 に通った 4 回は `_JAVA_OPTIONS=-Xmx3g` を指定していた（`panel-two-rounds` だけで 9〜24 分）。12-08 に 3 GB で走らせた 1 回は完了前に中断した |
| SwiftSyntax の規則の compile | 2.3 秒 | 上の試作の `swiftc`。走らせる時間は 1 ファイルで 1 秒未満 |

### ADR とコメントの量（調査）

- **ADR**: 40 件のうち current 17、superseded 23。superseded の置き換え先がさらに superseded の鎖が 12 件。文は 878 文（current 339、superseded 539）。
- **コメント**: 追跡ファイル 187 のうち 100 ファイルに 576 行。Swift 378 行（文字列の中の `//` は 0 件と確かめた）、TLA 153 行（行頭の `\*` 147 行と `InputPanel.tla:4-9` の `(* *)` 6 行。自分でも数え直した）、Python 34 行（docstring を含む）、shell 12 行。
- **ADR への参照**（`decisions/` の外）: 特定の ADR を指す行は 6 行 7 件（`scripts/verify.py:397` と `docs/enforced-rules.md:11` が 0033、`docs/platform-observations.md:29` が 0031、`verify-formal-input-panel/SKILL.md:10,53` が 0040・0039、`backlog/backlog.md:64` が superseded の 0029 を 2 回）。ADR の仕組みそのものを指す行が 12 行（`AGENTS.md`、`docs/requirements.md`、`docs/information-management.md`、`.claude/rules/docs.md`）。Swift からの参照は無い。

### 繰り返したミス（調査）

全期間を対象にした。git は 678 commit の message を全件読み、fix と強制を入れた commit の本文と差分を確かめた。セッションは somniloq の Koecho の 3,043 セッション（2026-02-13〜12-16、Claude Code 294 組、Codex 1,145 組）の利用者の発言 10,428 件から、指示文の注入を除いた 3,018 件を対象に、訂正の語で 676 件を拾い、400 文字以下の 449 件は全文、長い 227 件は前後を読んだ。訂正の語を使わない長文の中の訂正は漏れている可能性がある。

同じミスが 2 回以上あるものを 1 種類とした。件数は直した commit またはセッションの訂正の数。

| ID | 種類 | 件数 | 証拠（直した commit、`^` はミスを含む親） | 今の強制 |
| --- | --- | ---: | --- | --- |
| M01 | 遅れて届いた非同期の完了が、新しい処理の状態を上書きする | 12 | 3240966、577dfcb、b69605b、b2d1530、bab4747、af73a8b | 無し。直すたびに UUID と guard をその場で書き、6 回以上別々の形になっている |
| M02 | 同じ働きの部品・判定を別々に作り、片方だけ直す | 9 組 | dc42a18 と 255fd03（一覧の index Binding、2.5 か月差）、ed08a05 と 26149e7（履歴の保存順）、59d937b と ea789dc（`ps` のロケール）、fa9bc4d、b6fffcc、893e4ac | 無し |
| M03 | 写し（言語一覧、`@State`、キャッシュ）が正本の変更に追従しない | 8 | 698033b→5c49ea8→2057204→1f98eed（言語一覧で 4 回）、f8c4083、4546b46 | 無し |
| M04 | 保存の失敗・読めない値を握りつぶす、メモリを先に更新する | 9 | bcd4463、7a8e0d9、79eb586、ed08a05、26149e7、5557513、2eefaea、0a6f057。セッション: 2026-02-18「Enable Historyをオフにしたら、履歴が全部消えた」 | 個別のテストだけ |
| M05 | 停止・切替・確定時の音声結果を重複・消失・復活させる | 13 | 6a552d1→412a58d→4ea951f、5fa2ed2、95085b5、bf7fa49、3926bee | TLA（97a9641）と型付き遷移（1e3cc74）。導入後も bf7fa49 と 3926bee が起きた |
| M06 | 確定中・処理中の操作を受け付ける | 8 | c5cb588、a7bff46、ac87c91、fa9bc4d、47eb6ab | 状態機械（1e3cc74）。fa9bc4d と 47eb6ab は導入後に View 側の独自の判定で起きた |
| M07 | クリップボード復元の changeCount の扱い | 6 | 3840d17、9eeb035、fe6c5eb、dac90cc、8c3261e | `Pasteboard.tla` |
| M08 | IME の変換中の本文を書き換える | 6 | f240eed、a71524b、145b7c2、cfe71ff、92c5d55、fae4943 | 本文変更の集約（691f5ac）。3 件はその後に起きた |
| M09 | スクリプトの子プロセスの寿命・入出力 | 7 | 660ccc8、1f39fc0、dbc2ac5、cf0b321、eeca1dd | 個別のテスト |
| M10 | テスト・検証・Preview・Debug 実行が普段使いのデータ・権限・通常版、またはテスト間で共有の domain に触れる | 11 commit、セッション 9 回以上 | 0699e44（hosted test が普段の設定を正規化して書き戻した）、d2545c7（別 ID の検証版が固定 path で普段の履歴を共有）、f850cb2（package テストの `AppState()` が `swiftpm-testing-helper` の domain に書いた。普段使いの domain ではない）、b4f3c6d、7b3bb37、779ceda。セッション: 2026-09-21「実際消えてるけど」、2026-10-06「別bundle idにすればいいのでは」「これは今困ってるんだから別にしようってことでいいんじゃないの」、2026-12-10 に「eval Debug runs with the real bundle ID」が残したキーを消した | `Settings()` が compile エラー（26b0044、以後再発なし）、`isTesting` の分岐、通常版の process の比較 |
| M11 | UI 文字列のローカライズ漏れ・catalog の未同期 | 9 | 166f50e、f6e8fd0、9bcb843、0f3d729。セッション: 2026-09-25「3回目位」 | `verify.py strings`（7a7d4f7）。導入後も 0f3d729（Package の中で作る文字列は gate から見えない） |
| M12 | 検査が空振りで通る、古い成果物を見る | 6 | 7fcc0b1、946ac3d、d3a9ef2、2a48cb6 | `scripts/test_verify.py` |
| M13 | `ps` の出力がロケールに依存する | 2 | 59d937b（session.py）、ea789dc（verify.py） | ファイルごとのテスト。`session.py:33` は今も `LC_ALL=C` |
| M14 | 文書・参照先が移動や実装に追従しない | 8 | 958ae1a→fdd6a80（存在しない blame の hash）、4f3d0a1、b55a36a | 無し |
| M15 | 実画面確認でアプリを起動し、権限のダイアログで止まったまま残す | セッション 6 回以上 | 2026-09-26「なんでアプリ4つも起動しっぱなしなの」、2026-09-28「毎回マイクの許可などで止まって」 | verify-koecho の所有記録と cleanup |

数えたが種類にしなかったもの: Swift の警告を残す（aa23286、b632e80。warnings as errors 以後は再発なし）、xcstrings の差分を捨てる（`verify.py strings` で機械化済み）、確認の手順や報告の文章が読めない（セッション 7 回以上。文章の質なので「検査にできないもの」N7）、頼んでいない範囲に手を出す（セッション 7 回以上。同 N7）、Codex を MCP で呼ぶ（リポジトリの外の設定。2026-07 以降は出ていない）。

`docs/enforced-rules.md` の 6 規則のうち、Core の import 境界（c37f3e7）だけは履歴に実際の違反が無い（`git log -G` で 0 件）。

### 必ず確かめた 3 種類

1. **同じ部品の作り分け**: ある。認識言語のメニューが入力パネル（`InputPanelToolbar.swift:134-158`）とメニューバー（`MenuBarContent.swift:78-110`）で別々に作られ、チェックの出し方・出す条件・矢印の 3 点が違う（backlog の「言語メニューの矢印」はこの差）。確定時自動実行の無効の条件が 2 通り（上の「同じ働きの判定の作り分け」）。読み込み保護の通知が `ScriptManagementView.swift:164` と `ReplacementRuleManagementView.swift:153` に同じ形の 2 つの struct としてあり、同じ文言の表示がほかに 2 か所。リセットの確認ダイアログが 3 か所、ショートカット欄の行が 2 か所、スクリプトの並べ替えが 2 系統（算法と保存の入口の両方）。共通部品を使わせる規則は無い（調査）。
2. **検証用と普段使いの混同**: ある。Xcode の Run と hosted test の host が普段使いと同じ bundle ID で動き、同じ設定・履歴・TCC の domain を使う（自分で確かめた）。Run では旧履歴の移行と起動時の履歴の整理も走る。Preview では `KoechoApp.init` が呼ばれ（b4f3c6d）、設定と履歴の差し替えは `isTesting` しか見ない（`KoechoApp.swift:50-62`）ので、Preview が普段の domain を読む（書くかは未確認）。verify-koecho の検証版も既定のホットキー（左 fn）を普段使いと同じに監視する（調査）。
3. **データを保存する処理**: 入口は散らばり、失敗を黙って捨てる箇所がある（調査）。UserDefaults への書き込みは 7 つの `*Settings` 型に約 40 か所あり、`save()` と `didSet` の 2 通りが混ざる。キー名の正本が `SettingsLoadFailure.rawValue` と直書きの文字列の 2 つある。履歴は `HistoryStore.saveAndPublish` に 1 本化済みだが、貼り付け後の追加（`InputPanelController.swift:250`）・`deleteEntry`・purge の失敗は log だけで利用者に知らせない。保存は同期で debounce は無く、保存の失敗で終了や窓を閉じる操作が進んでしまう経路は見つからなかった。ただし、数値の欄（`GeneralSettingsView.swift:29` のクリップボード復元の遅延、`ScriptManagementView.swift:90` の時間切れ）は `TextField(value:format:)` で、入力を確定する前に窓を閉じると、打った値が保存されない可能性がある（推測。確かめていない）。終了で待つのはクリップボードの復元だけで（`AppTermination.quit`、8c3261e）、ログアウトなど OS からの終了はこの待ちを通らない。

## 残す役割の一覧

ADR は文、コメントは行で数えた（調査）。

| 分類 | ADR（文） | コメント（行） | 扱い |
| --- | ---: | ---: | --- |
| D1 コードの言い直し | 79 | 165（うち `// MARK:` 124。grep では `// MARK:` は 125 行あり、1 行は別の分類に入れた） | 消す |
| D2 superseded・経緯 | 569（うち superseded 539） | 1 | 消す（git が持つ） |
| D3 ほかの実体が持つ | 63 | 83（うち TLA 46。`verify-formal-input-panel` の「守る規則」表が持つ） | 消す |
| D4 慣習の doc comment | 3 | 52 | 消す |
| X 機械が読む指令 | — | 10（shebang 8、`swift-tools-version` 1、`CHANGE-VERIFY:` 1） | 残す。上限の数に入れない |
| R 守るべき役割 | 164 | 265（うち TLA 106） | 下の表。仕組みに置き換えてから消す |

R をまとめた役割と、履歴から見つけたミス（M）の対応を下に置く。「今の強制」は調査が実際にテスト・型・検査の名前を探した結果で、それが本当に落ちるかは mutation で確かめていない。

| ID | 役割 | 量 | 代表の元の文 | 防いでいる誤った変更 | 今の強制 | ミス |
| --- | --- | --- | --- | --- | --- | --- |
| R01 | AppKit・SwiftUI・XCTest の癖への回避策 | 35 行・1 文 | `VoiceInputTextView.swift:42-43`「Subviews must not be added during IME composition」 | 回避策（runloop 後の再試行など）を消す | 一部（marked text のテスト） | M08 |
| R02 | 音声・CoreAudio・Speech・locale の外部の挙動への依存 | 18 行 | `SpeechModelVerificationCache.swift:7-10`「must not be persisted as availability」 | キャッシュを永続化する、audio callback で確保や lock をする | 一部 | — |
| R03 | 非同期・取消・古いセッションやコールバックの所有 | 16 行 | `SpeechAnalyzerEngine.swift:451`「delayed callbacks cannot affect another start」 | await の後の確認を外す、tap を回をまたいで共有する | 一部（個別のテスト、TLA の `ScriptOwnedByRound`・`StaleSpeechHidden`） | M01 |
| R04 | 子プロセスの実行環境と shell 文字列の契約 | 7 行・4 文 | `ScriptRunner.swift:56-57`「Do not pass untrusted input as `scriptPath`.」 | shell injection、SIGPIPE の扱いを外す | 一部（`docs/script-interface.md`、`passesKoechoEnvironmentVariables`）。`scriptPath` は `String` | M09 |
| R05 | 置換の座標（UTF-16）・連鎖しない・重なりの扱い | 23 行・26 文 | `ReplacementEngine.swift:163-164` | 連鎖して適用する、座標をずらす | 一部（個別のテスト） | — |
| R06 | テスト・検証から普段の設定と履歴を隔離する | 13 行・3 文 | `KoechoApp.swift:58`「Never fall back to .standard」 | `.standard` や普段の履歴に触れる | 一部（`Settings()` が compile エラー、hosted test の隔離のテスト） | M10、M15 |
| R07 | 保存データの意味・形・移行 | 6 行・13 文 | `ShortcutKey.swift:76`「Empty Data records an explicitly disabled shortcut」 | 空の Data と欠損を同じに扱う、旧キーを読み戻す | 一部。保存キー全体を固定するものは無い | M04 |
| R08 | 見た目・レイアウトの意図 | 4 行 | `InputPanelToolbar.swift:103` | 幅の固定を外す | 無し | M02 |
| R09 | テストの組み立ての意図 | 21 行 | `VoiceInputTextViewTests.swift:484` | fixture を単純化する、直列実行から外れる | 一部 | — |
| R10 | build・検証の道具の外部の挙動 | 9 行 | `verify.py:401`「unittest on Python 3.9 exits 0 even when discovery finds no tests」 | テスト 0 件を成功とみなす | 一部（`test_verify.py`） | M12、M13 |
| R11 | 形式モデルの動作と Swift の入口の対応 | 64 行・8 文 | `InputPanel.tla:84-86` | モデルの外で状態を変える経路を足す、反例を誤った入口へ照合する | 一部。対応そのものは照合されず、すでにずれている | M05、M06 |
| R12 | 形式モデルの抽象化・前提・故障の切り分け | 45 行・3 文 | `InputPanel.tla:824` | 探索を狭める、故障を取り違える | 一部（`verify.py` の FAULTS と到達例）。TLC は `check` に含まれない | M05 |
| R13 | 確定テキストの正本と入力欄の書き込み経路 | 2 行・13 文 | ADR 0022「書き込みは `setInputText(_:)` だけを通す」 | storage を直接編集する | 一部（`private(set)`） | M08 |
| R14 | 設定は Window で作り、`Settings` scene を使わない | 10 文 | ADR 0002 | `Settings` scene に戻す | 無し | — |
| R15 | `ModifierTapDetector` は純粋な状態機械、timer は `HotkeyService` | 6 文 | ADR 0007 | detector に timer を入れる | 一部 | — |
| R16 | ショートカットの記録は `performKeyEquivalent` で取る | 1 行・6 文 | `ShortcutKeyRecorder.swift:215` | local monitor や `onKeyPress` に置き換える | 一部 | — |
| R17 | `OutputVolumeDucker` を `AudioDeviceManager` と共有しない | 9 文 | ADR 0014 | 重複を見て共通化する | 無し | — |
| R18 | デバイス名を UID と一緒に保存する | 5 文 | ADR 0015 | 実行時のキャッシュに置き換える | 一部（`persistsAudioInputDeviceName`） | M04 |
| R19 | Settings の Scripts 一覧は `.onMove` を保つ | 9 文 | ADR 0026 | `reorderContainer` に置き換える | 無し | M02 |
| R20 | 入力欄は自前の `NSTextView`（TextEditor の内部探索・swizzling をしない） | 7 文 | ADR 0028 | TextEditor や swizzling に戻す | 無し | — |
| R21 | 対応 OS・言語モード・並行性の設定を SDK の更新で変えない | 5 文 | ADR 0030 | Xcode の更新のついでに設定を変える | 無し。ADR とコードはすでにずれている | — |
| R22 | 計測は AUHAL、認識は AVAudioEngine。デバイスは初期化前に指定する | 1 行・8 文 | `AudioInputLevelMonitor.swift:188` | `installTap` に戻す、指定の順序を入れ替える | 無し | — |
| R23 | module の責務の割り当て | 6 文 | ADR 0033 | Platform に画面を置く | 一部（`module-boundaries`） | — |
| R24 | 音声認識は SpeechAnalyzer だけにする | 8 文 | ADR 0030 | Dictation に戻す | 一部 | — |
| R25 | 認識結果を文字列の一致で消さない | 14 文 | ADR 0039 | 文字列の比較で重複を消す | 一部（`consecutiveFinalResultsPreserveRepeatedSpeech`、TLA の `BodyFollowsEdits`） | M05 |

コメント・ADR に対応する役割が無いミスは、M02（部品の作り分け、R08・R19 と一部重なる）、M03（写しの追従）、M07（クリップボード）、M11（ローカライズ）、M14（参照の追従）。これらも下の設計で扱う。

## 役割ごとの設計

### 記号

- 【compiler】型・可視性・module で compile error にする。第一の手段とする。
- 【既存】今ある検査。
- 【新】足す検査。
- 【規則】横断 C の構文木の規則。型の解決はできないので、型が要るものは compiler の側に置き、規則は「書いてよい場所を限る」用途にする。

### 案 0. compiler の境界でどこまで止まるか

Koecho はすでに `KoechoCore`（Foundation などだけを import）と `KoechoPlatform` の 2 module に分かれている。module を増やす作り替えはしない。止められるものは同じ module の中の手段で止める。

| 手段 | 止めるもの | 使う役割 |
| --- | --- | --- |
| 既定値の無い初期化引数 | 普段の domain・path を暗黙に使う | R06（`Settings(defaults:)` で実績あり） |
| `fileprivate init` と作成口 1 つ | 所有のトークンを持ち主の外で作る | R03、M01 |
| `private(set)` と書き込みの関数 1 つ | 保存前にメモリだけを更新する | R07、M04、R13 |
| `CaseIterable` な enum | 設定のキー名の正本を 1 つにする、全キーをテストに回す | R07、M04 |
| 区別した型（`ShellCommand`、`UTF16Range`） | shell 文字列と path、座標の単位の取り違え | R04、R05 |
| 共通の View を 1 つにして元を消す | 同じ部品の作り分け | M02、R08、R19 |

### 横断の仕組み

#### A. 外から見える面を golden に固定し、版を切るときに利用者と確かめる

- golden は `scripts/testdata/*.golden` に置き、`verify.py check` の段 `surfaces` が今の値と比べる。更新は `KOECHO_UPDATE_GOLDEN=1` で書き直し、差分を commit に含める。
  - `persistence-surface.golden`: UserDefaults の全キー（キー名、保存形式、nil の表し方）と、履歴の JSON の形。キーの一覧は、R07 の節で作る設定キーの enum から作る。
  - `script-interface.golden`: スクリプトに渡す環境変数の名前と、継承する変数の規則（`docs/script-interface.md` の契約）。`scripts/test_echo_env.py` の仕組みを使う。
  - `build-settings.golden`: target と構成ごとの `PRODUCT_BUNDLE_IDENTIFIER`、`MACOSX_DEPLOYMENT_TARGET`、`SWIFT_VERSION`、default isolation、approachable concurrency、`ENABLE_APP_SANDBOX`、警告の扱い、entitlement のキー、`Package.swift` の tools version と swiftSettings。`plutil -convert json` で pbxproj を読む（`xcodebuild -showBuildSettings` は遅いので使わない）。R21 を持ち、ADR 0030 のずれのような食い違いを作れなくする。
- `scripts/human-review.sh <前の tag>`: その tag から今までに変わった golden の行、検査（テスト関数、`verify.py` の段、規則、TLA の FAULTS）の増減、例外（コメントの上限の変更、規則の例外、抑制）、`.xcode-version`、`specs/` を一覧にする。面・検査・例外の変更が正当かは機械で決められない（N8）ので、見る場所を 1 つにする。
- 一覧を読む時期: 版を切るときの利用者の手順は ebf10fa で `docs/release.md` から外し、`（本人確認）` タスクにまとめた。これに合わせ、`docs/release.md` には足さず、面・検査・例外を変えるタスクがある版の見出しに「`human-review.sh` の一覧を読む」`（本人確認）` タスクを置く。未完了の `（本人確認）` タスクがあれば版を切らないので、読まずに版を切ることはない。
- 検査の例外は 1 か所に集めない。まず構造で消し、残るものは該当行に理由だけを書く。

#### B. コメントの ratchet

- ファイルごとのコメント行数の上限を `scripts/testdata/comment-budget.golden` に置く。新しいファイルの上限は 0。
- 数え方: Swift は SwiftSyntax の trivia（文字列の中の `//` を数えない。C の runner の上に作るので、C の仕組みを先に作る）、Python は `tokenize` の COMMENT と docstring、shell は `#`（shebang を除く）、TLA は `\*` と `(* *)`。X（shebang、`swift-tools-version`、`CHANGE-VERIFY:`）は数えない。
- 【新】段 `comment-budget`。上限を超えたら失敗する。下回ったら、表を下げるよう失敗する。
- TLA のファイルにも上限を置くが、増やさないためだけに使う。減らす目標は置かない（利用者の決定 3）。減るのは、`links.tsv` に移す対応のコメント（R11）と、`verify-formal-input-panel` の表が持つ D3 の分だけにする。抽象化と前提のコメント（R12）は残してよい。
- 更新のモードは上限を上げられない（`min(旧, 今)` にしか書き直さず、今が多ければ失敗する）。上げるには golden を手で書き換え、その差分が A の一覧に出る。
- ratchet を入れるタスクで、`docs/information-management.md:41`（Why not はコードコメントに書く）を、名前・型・検査の失敗文・commit の本文に書く形に改める。
- 失敗文: `%s has %d comment lines, budget %d: Koecho is removing code comments. Express the reason as a name, a type, or a check's failure message; put history in the commit body`
- 限界: 古い 1 行を消して新しい 1 行を足す入れ替えは行数が同じで通る（N9）。

#### C. 構文木の規則と違反 fixture

- 規則は `scripts/source_rules/` の Swift の実行ファイル（toolchain の SwiftSyntax を link）と、Python 向けは `ast` で書く。`verify.py check` の段 `source-rules` が compile して走らせる。
- 規則ごとに `scripts/testdata/source-rule-violations/<規則>/` を置く。**条件表の 1 行 = 実装の guard 1 つ = その guard を外す mutation 1 つ = その mutation で通ってしまう fixture 1 件** とする（Markhop で、違反の形を数えた表は同じ guard を通る形を区別できず、見逃しが繰り返し見つかった。`52bf8ed`）。runner は表のすべての行を実行し、実行しなかった行があれば失敗する。
- 名前や path で対象を探す規則は、対象が 1 つも見つからなければ失敗する（M12 の空振りを防ぐ）。
- 規則の一覧と guard の数、規則ごとに見ない形は「計画」の表に置く。
- 所要時間の見込み: SwiftSyntax の規則の compile は 2.3 秒（測った）。走らせる時間と、`surfaces`・`adr-references` の時間は測っていない。ファイルを読むだけなので数秒と見込む（推測）。`comment-budget` の実測は「検査の所要時間」の表に記録した。後続の段も追加時に測り、同じ表に足す。

#### D. 重い検査の gate

- CI は作らない。gate は `scripts/verify.py check` の 1 本のまま。
- 【新】段 `formal`: モデルの入力（`specs/input-panel` の追跡ファイル）の hash を、全件が通ったときに追跡ファイル `specs/input-panel/verified-inputs.sha256` へ記録する。`check` は毎回この hash を今のモデルの入力と比べる（1 秒未満）。
  - 一致すれば TLC を走らせず「通した入力と同じ」と `result.json` に記録する。コードだけの変更はここに入る。
  - 一致せず、`git status --porcelain -- specs/input-panel` が空でない（未コミットの変更がある）ときだけ TLC を走らせ、通れば記録を更新する。
  - 一致せず、未コミットの変更も無い（モデルを `check` を回さずに commit した）ときは、TLC を走らせずに「通した記録が無い」で失敗する。直すには `verify.py formal` を明示して走らせる。
  - `check` の既定の段ごとの timeout（600 秒、`scripts/verify.py:463`）では全件が終わらないので、`formal` には専用の timeout（40 分）を置く。全件が 30 分を超えたら、探索の範囲（bounds）を見直すタスクを立てる。TLC は `.tla` と `verify.py` だけを読み、Swift を読まないので、コードの変更で走らせてもモデルとコードのずれは見つからない。ずれは R11 の対応表が持つ。
- `formal` を足す前に、旧既定の heap でメモリ不足だった全件検査が既定の設定で完走することを確認した（上の表）。`check` の残り（134 秒）に比べて重いので、毎回は走らせない。
- `history-ui-tests`（約 1 分、デスクトップを操作する）の条件は今の `docs/verification.md` のまま変えない。

#### E. lint

- SwiftLint は入れない。custom rule は正規表現で、構文木も型も見られない。禁止の API や書いてよい場所は C の規則で行う。
- 警告は既にエラー（既存）。抑制（`@unchecked Sendable`、`nonisolated(unsafe)`、`@preconcurrency`）は C の規則が数え、増減を A の例外の一覧に出す。置くときは該当行に理由を書く。
- 【新】段 `docs-links`: Git の追跡対象である Markdown の作業ツリーを読み、相対リンクの先と、Markdown のリンク先で `#` が指定する見出しの存在を確かめる（M14）。`f67170cb` の `.agents/skills/verify-formal-input-panel/SKILL.md:8,99,101-105` では、消失した見出しへの参照を 7 件検出した。
- 【規則】SR10: 抑制（`@unchecked Sendable`、`nonisolated(unsafe)`、`@preconcurrency`）を数え、増減を A の例外の一覧に出す。

### 環境の固定

#### Xcode の版

- リポジトリ直下に `.xcode-version`（中身は `27.3` の 1 行）を置く。
- 【新】`verify.py` の xcodebuild・`swift` を使うすべての action（`check` の各段、`build`、`app-tests`、`package-tests`、`history-ui-tests` など）と、verify-koecho の `build_launch.py build` が、最初に `xcodebuild -version` の 1 行目と `Xcode <.xcode-version の値>` を比べ、違えば何もせずに失敗する。失敗文で `DEVELOPER_DIR=/Applications/<その版>.app/Contents/Developer` での選び方を示す。`.xcode-version` が無ければ失敗する。
- `docs/xcode.md` の「通常は現在の `xcode-select`、Beta が必要な run だけ `DEVELOPER_DIR`」は「`.xcode-version` の版を `DEVELOPER_DIR` で選ぶ」に置き換える（検査が正本になるので、文書は選び方の 1 行だけにする）。
- Xcode を上げる変更は `.xcode-version` と `build-settings.golden` を同じ commit で変え、`human-review.sh` の一覧に出る。
- 届かない範囲: Xcode の MCP（`BuildProject`、`RunSomeTests`）は開いている Xcode をそのまま使い、`.agents/skills/verify-koecho/scripts/ui.py:18` の `xcrun swiftc` もこの照合を通らない。照合するのは版（`27.3`）だけで、build 番号（27C47）は比べない。

#### 検証・Debug 用の bundle ID

構造で既に分かれているものと、分かれていないものを先に確かめた（「確かめた事実」）。

- verify-koecho の検証版（`com.ryotapoi.Koecho.Verification`）と履歴の UI テスト（`com.ryotapoi.Koecho.HistoryUITest`）は、準備スクリプトがすでに別 ID で作っている。変えない。
- 分かれていないのは Xcode の Run と hosted test の host で、どちらも Debug 構成の `Koecho.app` である。Run は準備スクリプトを通らないので、スクリプトでは分けられない。**Debug 構成そのものの bundle ID を `com.ryotapoi.Koecho.Debug`、表示名を `Koecho Debug` にする**（pbxproj）。Release は `com.ryotapoi.Koecho` のまま。verify-koecho と履歴の UI テストは build 設定の上書きで今の ID を保つ。
- これで、Run・`RunProject`・hosted test・Preview は普段使いと別の UserDefaults の domain、別の TCC の登録、別の履歴の場所（bundle ID から導くため）を使う。普段の domain を守るための監視（hosted test の前後で普段の plist の hash を比べる案）は足さない。
- 【新】`build-settings.golden` が Debug と Release の ID を固定し、加えて「Debug の ID が Release と同じなら失敗」を独立の guard にする。
- 比べた得失:
  - 得るもの: Debug と hosted test の経路（0699e44 の設定の書き戻し、2026-12-10 の Debug 実行が残したキー、`setFrameAutosaveName` の窓枠）の書き込み先が、普段使いの domain ではなくなる。書き込む経路そのものは残るので、テスト間の干渉は SR1 で止める。保証は Debug 構成で動かすときに限る（`verify.py` は `-configuration Debug` を指定している）。2026-10-06 の利用者の発言は、許可の取り直しより分離を選んでいる（「別bundle idにすればいいのではとも思うけど」「これは今困ってるんだから別にしようってことでいいんじゃないの」）。
  - 失うもの: Xcode から動かす Debug 版で、マイク・アクセシビリティ・（環境によって）入力監視の許可を一度出し直す。Debug 版からは普段のスクリプト・置換ルール・履歴が見えなくなる。アプリは `LSUIElement` で、メニューバーには `MenuBarExtra("Koecho", image: "MenuBarIcon")` のアイコンだけが出るので、表示名はメニューバーには見えない（見えるのは許可のダイアログとシステム設定の許可の一覧）。普段使いと同じアイコンが 2 つ並びうるので、Debug 構成だけメニューの先頭に `Koecho Debug` と出して見分ける。
  - 許可が再ビルドで続くか: 2026-12-16 に `codesign -d -r-` で見ると、DerivedData の Debug の `Koecho.app` の designated requirement は `identifier "com.ryotapoi.Koecho"` と Apple Development の証明書の名前で、build ごとの hash を含まない。`/Applications/Koecho.app`（普段使い）は同じ identifier と Developer ID の team 5AGP9L4RNN。TCC は許可を bundle ID とこの要件で覚えるので、Debug を別 ID にしても、再ビルドで許可は消えず、出し直しは証明書を更新したときだけになる（推測。本人確認のタスクで確かめる）。今は同じ ID に別の要件の 2 つのアプリがあるので、交互に動かすと許可が食い違っている可能性がある（推測）。分ければ、この食い違いもなくなる。
  - bundle ID を分けても分からないもの: クリップボード（`NSPasteboard.general`）、⌘V の送信先、システムの出力音量、スクリプトが外部に与える影響、Speech のモデル資産。どれも保存データではなく、hosted test は mock を注入する（`docs/verification.md`）。
- Sandbox が無効なので、bundle ID を分けてもファイルの保存先は分からない（d2545c7 の前は ID が違っても履歴を共有していた）。保存先を bundle ID から導く形を守る規則を SR1 に入れる。

### 役割ごとの案

#### R06・M10・M15 普段使いの隔離

- 構造: 上の Debug の別 ID。
- 【compiler】既存の `Settings(defaults:)`（既定値なし）を保つ。
- 【規則】SR1: composition root（`KoechoApp.swift` と `HostedTestDefaults.swift`、`LoggerSubsystem.swift` の subsystem）の外で、次の 5 つを禁じる。
  - `UserDefaults.standard`
  - 引数の既定値の `.standard`（26b0044^ の `Settings.swift` の `defaults: UserDefaults = .standard`）
  - 呼び出しの引数に渡す `.standard`（`Settings(defaults: .standard)` の形）
  - `"com.ryotapoi` で始まる文字列リテラル（d2545c7^ の `HistoryStore.swift` の固定の `"com.ryotapoi.koecho"`）
  - `setFrameAutosaveName`（今の `InputPanelController.swift:94`）
  - テスト target（`KoechoTests`、`Packages/KoechoKit/Tests`）にも、文字列リテラル以外の 4 つを当てる。今の HEAD では `AppStartupSettingsTests.swift:25,48,51,54,63,69`、`InputPanelControllerTests.swift:99`、`HistoryStoreTests.swift:38,39,419`、`ClipboardPasterTests.swift:39` が落ちる。注入した suite に置き換えるか、普段の domain に触れないことを確かめるテストは該当行に理由を書いて例外にする（例外は A の一覧に出る）。
  - 今の `InputPanelController.swift:94-95` は、窓枠の保存名と既定位置の判断を composition root から渡す形に直す。
  - 0699e44 のミス（host の起動が普段の設定を書き戻した）は composition root の中で起きたので、SR1 では止まらない。止めるのは Debug の別 ID と `debug-id` の検査である。
- 【新】Preview: `makeInitialAppState` と `makeInitialHistoryStore` の判定は `isTesting` しか見ないので、Preview は Debug 構成の domain と履歴を読む（Debug の別 ID の後は、普段使いの domain ではない）。害は Debug で動かしたデータと混ざることだけなので、優先度は低い。判定を Preview も含む 1 つの「隔離して動く理由」の enum にし、Preview でも一時の suite と一時ディレクトリを使うことをテストで確かめる。各 View の Preview が使う固定名の suite（`UserDefaults(suiteName: "preview-...")`、28 個）は普段の domain ではないので、対象にしない。
- M15（起動したアプリが権限のダイアログで止まったまま残る）: 検証版は固定の ID・署名・path で許可が続く構造が既にある。【既存】`cleanup` の後に検証版の process が残れば失敗する検査（`Verification process remains`、`test_session.py:94,100,157,162,225` が確かめている）。足さない。

#### R07・R18・M04 保存データ

- 【compiler】設定のキーを `CaseIterable` な enum 1 つにし、直書きの文字列と `SettingsLoadFailure.rawValue` の 2 つの正本を 1 つにする。各 `*Settings` の書き込みを型ごとに 1 つの `save` に寄せ、`didSet` と `save` の混在をなくす。
- 【新】enum の全キーに「型の違う値」「壊れた JSON」を書いてから `Settings(defaults:)` を作り、保存値が残ることと読み込み失敗が報告されることを確かめる表のテスト。79eb586（`hotkeyConfig`）と bcd4463（`scripts`、`replacementRules`）の修正を今のコードで戻すと失敗する見込み。キーを足せば自動で対象になる。
- 【型】SR2: `HistoryStore.entries` は読み取り専用の計算プロパティとし、実体は非公開の型の `private(set)` にする。実体は読み込み時に初期化し、以後は保存成功後にだけ反映する。ed08a05^ と 26149e7^ の `add`・`deleteEntry`・`purge`・`clear` の直接変更はコンパイラが拒否する。実体の型自身に保存を通らない変更口を追加することまでは防げない。
- 【既存】書き込めない場所で追加・整理・削除・全消去・初期化が失敗しても、保存済みの履歴と表示が変わらないテスト（`HistoryStoreTests.swift` の `failedMutationPreservesSavedHistoryAndCanBeRetried` など）。足さない。
- 【新】A の `persistence-surface.golden`。
- 履歴の追加の失敗を利用者に知らせるか、OS からの終了（ログアウトなど）でクリップボードの復元を待つか、数値の欄を確定せずに窓を閉じたときに値を保存するかは、今の要件に無い。挙動の変更なので、この設計では決めず「決める」タスクにする。

#### R03・M01 非同期の所有

- 【compiler】「開始ごとに作る所有のトークン」の型を 1 つ作り（`fileprivate init`、作成口は持ち主の `begin()` だけ）、完了の反映はトークンが今のものと一致するときだけ通る同期の closure で行う。今その場で `UUID` と guard を書いている 6 か所以上を置き換える（置き換える箇所は着手時に数える）。
- 【新】完了を手で遅らせられる注入点で「A を開始 → B を開始 → A が完了」を各境界で走らせ、B の状態が残ることを確かめる。b2d1530 などの修正の guard を今のコードで外すと失敗することで示す。
- 【規則】SR9: 状態の持ち主の型の中（`Task {` の本体と async 関数の両方）で、`await` より後の `self` のメンバーへの代入は、トークンの反映 closure の中にだけ書ける。トークンの型は外で作れないだけで、使わずに代入するコードは compile が通るので、この規則で止める。今ある箇所は ratchet の基準に入れ、トークンに置き換えた分だけ下げる。b2d1530^ の `refresh`（async 関数で、await の後に無条件に `locales` へ代入する）の形で落ち、トークンを通した形で通ることを fixture で示す。

#### M02・R08・R19 同じ部品の作り分け

- 構造: 認識言語のメニューを、確定時自動実行と同じく 1 つの View（`RecognitionLanguageMenuContent` など）にし、入力パネルとメニューバーの 2 つを消す。チェックの出し方・出す条件・矢印は今の 2 つのどちらに揃えるかで見た目が変わるので、揃え方は既存の backlog の「言語メニューの矢印」タスクと一緒に決める。読み込み保護の通知、リセットの確認、ショートカット欄の行も 1 つずつにする。
- 【compiler】入力パネルの View（`InputPanel*.swift`）には、生の `isRunningScript`・`isProcessingConfirmation` を渡さず、状態の型が作る「今できる操作」の値 1 つだけを渡す。View が自分で判定を組み立てられなくなる。
- 【規則】SR5: `InputPanel*.swift` と `MenuBarContent.swift` の入力パネルの操作で、`.disabled(...)` の引数はその値のメンバー参照だけにする。名前が `can` で始まるかでは判定しない（View に `let canX` を置けば通ってしまう。fa9bc4d の修正自体が View に `let canChangeRecognition` を足す形だった）。今の HEAD の `Koecho/*.swift` には `.disabled(` が 28 か所あり、入力パネルの操作に当たる箇所（`InputPanelToolbar.swift:54,75,180`、`MenuBarContent.swift:29` など）を状態の型へ移してから入れる。設定画面の `.disabled(true)` や保護の判定は対象にしない。
- 【規則】SR6: View の中で `$x[index]` の Binding と、Binding の `get:` の中の `xs[index]` を禁じる。abf4301〜dc42a18^ と b50046c〜255fd03^ で失敗する見込み。
- 並べ替え（R19）: 設定の Scripts 一覧の `.onMove` は ADR 0026 の判断。【規則】SR8b で `ScriptManagementView.swift` の `reorderContainer` と `.reorderable` を禁じ、入力パネル側の並べ替えと算法・保存の入口を 1 つにする。
- R08（幅の固定）: 名前のある定数にし、式で導ける関係は式にする（N2）。
- 統合した後に、同じ働きの部品をまた別に作ることは止められない（N10）。統合した部品の名前で止められるのは、同じ部品の中身を別の場所に写す形だけで、同じ働きかは構文で判別できない。

#### M03 写しの追従

- 構造: 言語一覧の正本を 1 つにし、メニューバー・パネル・設定は導出だけにする（今は `downloadedLocales`、`languages.locales`、`reservedLocales` の 3 つ）。
- 【新】言語一覧を変える入口（設定で選ぶ、音声のオン・オフ、ダウンロード、解放、モデルの準備完了）を行にした表のテストで、各行の後に 3 つの表示が正本と一致することを確かめる。5c49ea8 の修正を今のコードで戻すと「音声オン」の行、2057204 の修正を戻すと「設定で変更」の行で失敗する見込み。

#### R11・R12・M05・M06 形式モデル

- 【新】モデルの動作と Swift の入口の対応表 `specs/input-panel/links.tsv`（動作の名前、Swift の型と関数の名前）を、今の `verify-formal-input-panel/SKILL.md` の表と TLA のコメント 64 行から作り、どちらも消す。検査は、表の Swift の名前が実在すること（SwiftSyntax で宣言を集める）、TLA のすべての動作が表にあること、表の動作が TLA にあること。今の TLA のコメントを表にした時点で、実在しない 4 つの名前で失敗する。表は名前の実在だけを見て、対応が正しいかは見ない（N4）。
- R12（抽象化・前提）は、`verify.py` の FAULTS と到達例が持つ部分を除き、検査にできない（N4）。
- 【新】M05: 状態の型（`InputPanelState`）の遷移の event の全 case が `links.tsv` にあることを検査する。Swift 側に新しい遷移の経路を足して表に無ければ落ちる。bf7fa49・3926bee は TLA の導入後に起きたので、モデルにない経路を足すことをこの検査で止める。モデルの外の順序（実機の認識器）は止められない（N6）。
- M06: SR5 と、View に判定の材料を渡さない型（上の M02 の節）が、View 側の独自の判定を止める。
- `verify-formal-input-panel/SKILL.md` の「守る規則」表は、formal-verification の原則が求める「利用者の言葉で書き、利用者が確認した規則」なので、この設計では消さない。

#### R04・M09 子プロセス

- 【compiler】`scriptPath: String` を区別した型（shell に渡すコマンド文字列）にし、外から来た文字列を直接渡せないようにする。
- 【新】振る舞いの違う fixture スクリプト（すぐ終わって大量に出力する、stdin を読まずに終わる、子孫を残す、stderr を大量に出す、時間切れ）の表のテスト。既存のテストが既にこの表の一部かを着手時に確かめ、足りない行だけ足す。
- 【既存】`script-interface.golden`（A）、`passesKoechoEnvironmentVariables`。

#### R05 置換の座標

- 【compiler】UTF-16 の範囲を区別した型にし、変換を 1 か所にする。
- 【既存】置換のテスト。【規則】SR11: 範囲の型の生の値に触れるのを変換の関数に限る。

#### R13・M08 本文の書き込みと IME

- 【既存】`private(set) var inputText`。【規則】SR11: 製品 Swift での `textStorage` の参照を、読み取りも含めて `Koecho/VoiceInputTextView.swift` の中に限る。
- 【新】本文を変える入口（音声の確定・途中、置換、スクリプトの出力、ロック、貼り付け失敗の復元、手動操作）を行にし、各行を「変換中の文字がある状態」で実行して、変換中の文字と確定済みの本文が残ることを確かめる表のテスト。92c5d55 の修正を今のコードで戻すとロックの行、fae4943 の修正を戻すと音声の確定の行で失敗する見込み。

#### M07 クリップボード

- 【新】書き込みを任意の時点に差し込める fake pasteboard を 2 つ用意し、「貼り付け → 他者が書く → 復元」「A の復元待ちの間に B へ貼る」を交互に並べたテスト。fe6c5eb の修正を今のコードで戻すと、2 つ目で元の内容を失うので失敗する見込み。
- 【既存】`Pasteboard.tla`（D の条件で走る）。

#### M11 ローカライズ

- 【既存】`verify.py strings`。
- 【規則】SR7: 2 つの guard を置く。
  - Package の public な `String` は 49 あり、UI に出るかは構文で判別できない。そこで UI に出るプロパティ（`AppState.errorMessage`、`voiceEngineStatus`、`voiceInputNotice`、`downloadError` など）の名前を規則の表で固定し、それらに文字列リテラルや補間を代入することを禁じる（0f3d729^ の `downloadError = "Download failed: \(…)"` の行に診断が出る）。表に無い新しいプロパティは止められない（N11）。
  - `Text`・`Label` などのキーの文字列に、かな・漢字など Latin 以外の文字を書くことを禁じる（f6e8fd0^ の `InputPanelScriptStrip.swift` の日本語のキーの行に診断が出る）。記号（`—`、`…`、`✓`）は対象にしない。今の HEAD の `InputPanelScriptStrip.swift:31`、`VoiceInputSection.swift:89,99`、`MenuBarContent.swift:92` は記号なので通る。

#### M12・M13・R10 検査の道具

- 【新】gate ごとに「必ず落ちる入力」の fixture（未訳の entry、存在しないテスト ID、テスト 0 件、古い抽出物、Core からの `public import AppKit`）を置き、`test_verify.py` で gate が失敗することを確かめる。直した各 commit（7fcc0b1、946ac3d、d3a9ef2、2a48cb6）の修正を今の `verify.py` で戻すと、fixture が通ってしまって失敗することで示す。
- 【規則】SR4（Python の `ast`）: `/bin/ps` を呼ぶのを 1 つの helper に限り、helper がロケールを `C.UTF-8` にする。59d937b〜ea789dc の間（2 ファイルが別々に呼ぶ）で失敗する見込み。今の HEAD も `session.py:32` と `verify.py:29` の 2 か所で落ちるので、helper にまとめてから入れ、`session.py:33` の `LC_ALL=C` も直す。

#### R14〜R17、R19、R20、R22、R24 採らなかった案に戻さない

ADR が「この形を採り、ほかを採らない」と書いているもの。履歴に戻した commit は無いので、意図して作った違反の fixture で効くことを示す。

- 【規則】SR8a: `Settings {` scene（R14）、`TextEditor` と swizzling の呼び出し（`method_exchangeImplementations`、`object_setClass`）（R20）、`startDictation` の selector（R24）、`AudioInputLevelMonitor.swift` の `installTap`（R22）。
- 【規則】SR8b: `ShortcutKeyRecorder.swift` の `addLocalMonitorForEvents` と `onKeyPress`（R16）、`OutputVolumeDucker.swift` からの `AudioDeviceManager` の参照（R17）、`ScriptManagementView.swift` の `reorderContainer`・`.reorderable`（R19）、`ModifierTapDetector.swift` の `Timer`・`DispatchQueue`・`Task`（R15）。
- 失敗文は「何を使うか」を示す（例: `%s uses a Settings scene: its Cmd+, shortcut does not work in this menu bar app; open the settings Window instead`）。

#### R21・R23・R25

- R21: A の `build-settings.golden` と `.xcode-version`。ADR 0030 の 6.0 は今の 6.2 を固定し直すことで消える。
- R23: 【既存】`module-boundaries`。Platform と App の割り当ては検査にできない部分が残る（N3）。
- R25: 【既存】`consecutiveFinalResultsPreserveRepeatedSpeech`、`repeatedFinalAfterLocalFinalizationIsInserted`、TLA の `BodyFollowsEdits`。足さない。

#### ADR と参照の整理

- superseded の 23 件を消す。current が引く superseded の箇所は、内容を引いているか経緯だけかを分け、前者は current 側へ写し、後者は消す。同じタスクで `AGENTS.md:21`（superseded の ADR を参照してよいという案内）を改める。
- 【新】段 `adr-references`: `decisions/` と `ADR 0` に続く 3 桁の表記を、`Koecho/`・`Packages/`・`KoechoTests/`・`KoechoUITests/`・`scripts/`・`specs/`・`docs/`・`AGENTS.md`・`.agents/`・`.claude/` で拒否する。移行の間は superseded の番号だけを拒否し、最後に全部を拒否する。`backlog/` は対象にしない（タスクは完了後も版を切るまで残り、ADR を消すタスク自身が番号を書く）。
- 【新】`decisions/` のファイル一覧を golden にし、減る方向にしか更新できないようにする。ADR を足すと落ちる（N7 の「ADR を増やす変更」を止める）。
- current の 17 件は、各 ADR の R の文が上の仕組みのどれかに対応づいた段で消す（「計画」の完了条件 1）。仕組みにも「消してよい理由」にも対応づかない文が残った ADR は、その文だけを残した形で残してよい（利用者の決定 2）。残すときは、対応づかない理由をタスクに書く。
- 最後に、残った ADR が無ければ `decisions/` を消し、`docs/information-management.md` の ADR とコードコメントの行を改める。残った ADR があれば、`decisions/` はそれだけを持ち、`information-management.md` は「新しい ADR を足さない」に改める（ADR → 型・可視性・検査の失敗文・commit の本文、コメント → 名前・型・失敗文・回避策を名前にした関数、superseded → git の履歴だけ）。

## 検査にできないもの

| # | 内容 | 理由 | 残す形と置き場 |
| --- | --- | --- | --- |
| N1 | AppKit・SwiftUI・XCTest の癖への回避策（R01、35 行） | 実機の OS の挙動。一部は hosted test で再現できるかもしれない（未確認） | 回避策を名前のある関数・型にし、名前に回避の中身を入れる。再現できたものはテストにする。経緯は commit の本文。回帰は実画面の確認（verify-koecho か本人確認） |
| N2 | 見た目の微調整値（R08） | 見た目の正しさは機械で決まらない | 名前のある定数と式 |
| N3 | module の中の責務の割り当て（R23 の残り）、テストの組み立ての意図（R09） | 責務や意図は構文で判別できない | fixture と関数の名前、commit の本文 |
| N4 | 形式モデルの抽象化と前提が妥当か（R12） | 機械では検査できない | FAULTS と到達例、`links.tsv`、formal-verification の独立した確認 |
| N5 | Speech・CoreAudio の外部の挙動（R02 のうち real-time thread の制約など） | 実機・OS の挙動 | 名前と既存のテスト。経緯は commit の本文 |
| N6 | 音声認識器が実際にどの順で通知するか（M05 の残り） | 実機の認識器の挙動 | TLA はモデル上の順序を網羅する。実際の順は本人確認 |
| N7 | 利用者に渡す確認手順や報告の読みやすさ、頼んでいない範囲に手を出すこと | 文章の質と判断 | 検査にしない。ADR を増やす変更だけは `decisions/` の一覧の golden が止める |
| N8 | 面・検査・例外の変更が正当か | 検出はできるが、正当かは人が決める | 版を切るときの `human-review.sh` の一覧（A） |
| N9 | コメントの入れ替え（1 行消して 1 行足す） | 行数が同じ | `human-review.sh` の一覧と、レビューでの読み |
| N10 | 統合した部品と同じ働きの部品を、別の名前で新しく作ること（M02 の再発） | 同じ働きかは構文で判別できない | 統合した部品の名前と、レビューでの読み |
| N11 | 規則の表やファイルで対象を限った規則の外に、同じ形を書くこと（SR7 の表に無い UI のプロパティ、SR8a・SR8b の対象ファイル以外に置いた禁止の API） | 対象を名前で限らないと誤検出が多い | 新しい対象を足すときに表を更新する。`human-review.sh` の一覧に規則の表の変更が出る |
| M16 | backlog の見出しの構造を崩す（セッション 3 回、2026-10-03・10-11 など） | 版以外の見出しや名前のない版も有効で、用途に合う階層は機械では決められない | backlog の変更をレビューで読む |

## 計画

### 範囲外（着手前に決めた）

- 今の `module-boundaries`（正規表現）を同じ診断の構文木の規則に置き換えること。履歴に違反が無く、置き換えても止まるものが増えない。
- SwiftLint・SwiftFormat の導入と、整形の検査。整形の崩れは繰り返したミスに出てこなかった。
- 挙動の変更: 履歴の追加の失敗を知らせる、OS からの終了で待つ、入力中の値を閉じるときに確定する。必要かを決めるタスクとして別に起票する。
- module を増やす作り替え（案 0）。
- `docs/*.md`・`.agents/skills/*`・`AGENTS.md` の自然言語を減らすこと（ADR への参照を除く）。この設計は ADR とコメントだけを対象にする。
- TLA のモデルの規則そのものを変えること。
- ヘッドレスの E2E テストの仕組み。backlog の「ヘッドレス E2E テストの方針を決める」が持つ。この設計の表のテスト（M01、M03、M08）は今の hosted test と package test で書き、E2E の方針が決まったら移すかをそのタスクで決める。Debug の別 ID は hosted test が普段のデータに触れる経路を消すが、テストのパネルが実際のキー入力を受けうる問題は解かない。

### 段の完了条件

1. **ADR の文の対応表**: 消す current の ADR の R の文を 1 つずつ、「固定するテスト・型・検査の名前」か「消してよい理由」に対応づける。表はタスクの作業の中で作り、この文書には置かない。
2. **違反 fixture**: その段で足した規則ごとに、条件表のすべての行が fixture で失敗し、今の HEAD で通る。
3. **過去のミス**: その段で足した型・検査ごとに、過去の実際のミスで落ちることを次の形で示す。過去のミスが無い役割は、意図して作った違反（mutation）で示す。
   - 構文木の規則: `git show <ミスを含む commit>:<path>` で取り出した 1 ファイルに規則を当て、診断がミスの行を指すことと、直した commit の同じ箇所では出ないことを確かめる。ファイル全体の失敗の有無では判定しない（直した後も同じファイルにほかの違反が残る例がある。fa9bc4d の後の `InputPanelToolbar.swift`）。
   - テストと型: 今の HEAD で、直した commit の修正（guard、順序、条件）を戻す mutation を当て、新しいテストが落ちることを確かめる。古い commit に新しいテストを持ち込まない（その時点に無い型や関数で compile できず、判定にならない）。
   - 古い commit で app と hosted test を実行しない。d2545c7（2026-10-06）より前は hosted test が普段の設定と履歴に触れる。
4. **ratchet**: その段で触ったファイルの上限が、消した R のコメントの分だけ下がっている。TLA のファイルは、上限が上がっていないことだけを確かめる。
5. **TLC**: `specs/` を変えたなら、`formal` の段が通る。

### 規則と guard の数

guard は実装したときの数で数え直す。下は設計の見込み。1 つのタスクに入れる guard は 6 つまでにする（Markhop では 33 規則を 1 タスクにして、1 回の修正の上限に当たった）。

| 規則 | 対象 | guard の見込み | 過去のミス | 見ない形 |
| --- | --- | ---: | --- | --- |
| SR1 | 普段の domain・固定 path・窓枠の保存を composition root に限る | 5 | 26b0044^、d2545c7^、今の HEAD | `UserDefaults()`、変数に入れた `.standard`、文字列を組み立てた suite 名 |
| SR2 | 履歴の `entries` を読み取り専用にし、保存成功後にだけ反映する型を使う | 0（コンパイラで検査） | ed08a05^、26149e7^ | 実体の型自身に保存を通らない変更口を追加する形 |
| SR4 | `/bin/ps` を helper 1 つに限る（Python） | 1 | 59d937b〜ea789dc、今の HEAD | `ps` を PATH から呼ぶ形 |
| SR5 | 入力パネルの操作の `.disabled(` を状態の値のメンバーに限る | 1 | fa9bc4d^、今の HEAD | 設定画面の `.disabled`、`.allowsHitTesting` など別の modifier |
| SR6 | View の index Binding を禁じる | 2 | abf4301〜dc42a18^、b50046c〜255fd03^ | 関数越しに index を渡す形 |
| SR7 | UI に出す Package のプロパティへの文字列の代入と、Latin 以外の文字のキー | 2 | 0f3d729^、f6e8fd0^ | 表に無いプロパティ（N11）、記号だけのキー |
| SR8a | 採らなかった案（Settings scene、TextEditor・swizzling、startDictation、installTap） | 4〜5 | mutation | 対象ファイル以外（N11） |
| SR8b | 採らなかった案（記録の monitor、Ducker の共有、並べ替え、detector の timer） | 4〜5 | mutation | 対象ファイル以外（N11） |
| SR9 | await の後の代入を反映 closure に限る（ratchet） | 1 | b2d1530^ の `refresh` | 状態の持ち主以外の型、Combine の sink |
| SR10 | Swift の並行性抑制の数え上げ | 1 | mutation | コメント・文字列・製品とテスト以外のソース |
| SR11 | 製品 Swift での `textStorage` の識別子参照を読み取りも含めて `Koecho/VoiceInputTextView.swift` に限定し、置換の格納座標を `ReplacementMatch` の初期化と `nsRange()` に閉じる | 2 | mutation | 文字列による KVC、`VoiceInputTextView` が外へ渡した storage の利用、`insertText` などの `NSTextView` API、置換以外の `NSRange` |
| links | `links.tsv` の両側の実在と、遷移の event の網羅 | 4 | 今の HEAD（4 つの実在しない名前） | 対応が正しいか（N4） |
| comment-budget | 上限の超過・未更新・更新モードでの引き上げ | 3 | mutation | 入れ替え（N9） |
| xcode-version | ファイルが無い、版が違う | 2 | mutation | MCP の build、build 番号 |
| debug-id | Debug と Release の ID が同じ | 1（比較できない入力も検査失敗） | 0699e44^（host が普段の domain を使った）、今の HEAD | Release 構成でテストを回すこと |
| formal | 記録と一致、未コミットの変更で不一致、commit 済みで不一致 | 3 | mutation | モデルとコードのずれ（links が持つ） |
| docs-links | 相対リンクの先、Markdown の見出し | 2 | `f67170cb`（7 か所の見出し） | 外部 URL、Markdown 以外の fragment |
| adr-references | ADR の番号と `decisions/` の参照、`decisions/` の一覧 | 2 | mutation | `backlog/` |

SR3（`removeTap(` を後始末の関数 1 つに限る）は案から外した。3c10577 の前後とも `removeTap(` は 4 か所で、規則がミスを見分けず、このミスも 1 回きり（M の表に無い）だからである。

### 段の順番

| 段 | 内容 | 理由 |
| --- | --- | --- |
| 0 | 形式検査の全件を既定のまま通す（heap の指定を `verify.py` に入れる）、横断 D の `formal` の段、`.xcode-version` と照合、Debug の別 ID、横断 C の runner と fixture の仕組み、横断 A（golden 2 つと `human-review.sh`）、横断 B の ratchet と分類 D1〜D4 のコメントの削除（C の runner と `formal` の段の後。TLA のコメントを消すので） | 後のすべての段の土台。ratchet で、消したコメントが戻らない |
| 1 | SR1・SR4（普段使いの隔離）、SR2（型で履歴の保存口を制限）、設定キーの enum と全キーの破損値テスト、superseded の ADR の削除と参照の検査、`docs-links` | 実データを失う害が大きく、安く止まる |
| 2 | 同じ部品の統合と SR5・SR6、言語一覧の正本と表のテスト、SR7、gate の必ず落ちる fixture | 起きた回数が多く、構造で止まる |
| 3 | 所有のトークンと SR9、IME の表のテスト、クリップボードの交互実行のテスト、子プロセスの表のテスト、`links.tsv` と遷移の event の網羅 | 影響が広い。先の段の上に載せる |
| 4 | SR8a・SR8b・SR10・SR11、型（`ShellCommand`、UTF-16 の範囲）、current の ADR を対応表ごとに消す | 役割の置き換え |
| 5 | 残りのコメント（TLA を除く）を名前・型・検査に移して消し、残すものを理由付きの一覧にする。`decisions/` を消し（消しにくいものは残す）、`docs/information-management.md` と `docs/enforced-rules.md` を改める | 対応する検査が揃った後 |

### 確かめられない確認

agent が確かめられず、`（本人確認）` タスクにするもの。

- Debug の別 ID で、Xcode から動かした開発版が許可を求め、許可を出した後に再ビルドしても許可が続くこと。普段の Koecho の設定・スクリプト・履歴が変わらないこと。再ビルドのたびに許可を求められるなら、利用者の決定 1 の条件が成り立たないので、分けるのをやめるかを利用者が決める。
- 面・検査・例外を変えたタスクがある版で、`human-review.sh` の一覧を読み、変更が意図どおりであること（横断 A の「一覧を読む時期」）。
