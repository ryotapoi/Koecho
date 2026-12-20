# Backlog

## 運用ルール

- Backlog には、今後着手でき、完了を判定できる作業を `- [ ]` 形式のタスクとして置く。
- 完了したタスクは `- [x]` にし、版を切る変更（バージョンを上げてタグを打つ変更）で消す。取りやめたタスクは消す。
- 対応要否を決める調査もタスクにできる。観察事実だけを残さず、判断したい問いと、判断をもって完了とすることを明示する。
- 粗いメモで起票してよいが、着手前に目的と受け入れ条件を読める粒度へ詰める。
- タスクの行には短い作業名を書き、説明は空行を挟んだ字下げ段落に分ける。
- バージョン番号を付ける場合は SemVer に従う。
- タスクは `###` 見出しでグループに分ける。バージョンが確定したグループだけ、`### v0.1.0 名前` のように見出しへ番号を付ける。
- グループが大きい場合は、`####` 見出しでさらに分割してよい。

## タスク

### v2.2.4 ADR とコメントの置き換えの仕上げ

現行の規則と検証の入口は [機械で強制している規則](../docs/enforced-rules.md) を参照する。既存の ADR を残した理由は以下の二つの ADR 整理タスクに記録している。

- [x] 設定画面と音声入力の作り方を、採らなかった案に戻さない規則を入れる

  設計の SR8a（`Settings` scene、`TextEditor` と swizzling、`startDictation`、`AudioInputLevelMonitor` の `installTap`）。過去の違反が無いので、意図して作った違反の fixture で各 guard が失敗することを示したら完了とする。

- [x] ショートカットの記録・音量・並べ替え・修飾キー判定の分け方を、採らなかった案に戻さない規則を入れる

  設計の SR8b（ショートカットの記録の monitor と `onKeyPress`、`OutputVolumeDucker` からの `AudioDeviceManager` の参照、設定の Scripts 一覧の `reorderContainer`、`ModifierTapDetector` の timer）。fixture で各 guard が失敗することを示したら完了とする。

- [x] 並行性の警告の抑制を一覧に出し、本文と置換の座標を書き換える場所を 1 か所に限る

  設計の SR10・SR11。抑制（`@unchecked Sendable`、`nonisolated(unsafe)`、`@preconcurrency`）の数を `human-review.sh` の一覧に出し、`textStorage` の読み取りを含む参照と UTF-16 の範囲の生の値に触れる場所を限る。fixture で各 guard が失敗することを示したら完了とする。

- [x] スクリプトのコマンドと置換の座標を、区別した型にする

  設計の案 0（`ShellCommand`、UTF-16 の範囲の型）。外から来た文字列を直接 shell に渡すコードと、単位の違う範囲を混ぜるコードが compile エラーになることを示したら完了とする。

- [x] current の ADR（0002〜0015）を、対応する検査に置き換えて消す

  設計の「段の完了条件」1 と、利用者の決定 2。0002、0006、0007、0008、0014、0015 の R の文を 1 つずつ、固定するテスト・型・検査か、消してよい理由に対応づけて消す。対応づかない文が残る ADR は、理由を書いて残してよい。

  0008 を削除した。現行の検査が及ばない次の制約は ADR に残した。

  - 0002：設定を単一の `Window` と `NavigationSplitView` にまとめ、固定幅のサイドバーのトグルを隠す構成。詳細部の一覧と詳細には `HStack` と `Divider` を使い、メニューに Cmd+, を表示しない。
  - 0006：コマンドが利用者の設定値だけに由来することと、ファイル選択時にパスがシェル用に引用されること。
  - 0007：検出器を純粋に保ち、タイマーを `HotkeyService` に置くこと。SR8b は `DispatchSourceTimer` や `NSEvent` を検出しない。300 ms の閾値と利用者設定の対象外にする判断も残した。
  - 0014：入力デバイス管理と CoreAudio ヘルパーを共有せず、出力音量制御のヘルパーを出力デバイスに限定すること。
  - 0015：マイク選択に応じた保存名の更新・消去・維持と、未接続時の表示。OS で改名した場合は再選択まで保存名が古いことを許容する。

- [x] current の ADR（0022〜0040）を、対応する検査に置き換えて消す

  上と同じ方法で、0022、0026、0027、0028、0030、0031、0033、0034、0037、0039、0040 を扱う。

  0027 を削除した。現行の検査が及ばない次の判断は ADR に残した。

  - 0022：確定本文の正本と表示用バッファの分離、および storage 編集と callback 抑制を入力欄内に限る境界。
  - 0026：Settings の Scripts 一覧で `.onMove` を維持し、入力パネルの script strip では新 API を使う判断。Settings の対象ファイルを検査する SR8b は新 API の名前の参照を拒否する。
  - 0028：SwiftUI のパネル内に自前の AppKit 編集欄を組み込み、編集・置換の機能をその境界に置く判断。
  - 0030：SDK 更新と言語モード・並行性の契約の変更を分ける判断と、音声認識を `SpeechAnalyzer` に一本化して locale・モデル・マイクをエンジン側で管理する境界。照合前の原文にあった Package tools version の 6.0 は現行の 6.2 と食い違っていたため除いた。
  - 0031：AUHAL の初期化より前のデバイス指定と、音声認識側の AVAudioEngine および選択デバイスの経路。SR8a は計測実装の `installTap` を拒否する。
  - 0033：単一 package として管理し、画面と UI に密接な配線を App に置く判断。import の検査は Platform に画面を置く変更を拒否しない。
  - 0034：一つの plain text ルールの適用内で生成結果を再照合しない契約と、編集行の識別に一時 ID を使う判断。
  - 0037：全文置換ボタンを置かない判断、表示方法、停止時間と非対話型プレビューなど、置換結果や候補のテストが覆わない UI の契約。
  - 0039：古いセッションの認識結果を捨て、再生成までの取りこぼしを受け入れる判断と、音量制御を含む Voice オフ時の制約。
  - 0040：型と遷移に責務を集約し、独立する作用を保つ判断と、TLC の操作列の自動再生を見直す条件。対応表の検査は Swift とモデルの意味の同等性を保証しない。

- [x] 残りのコメントと `decisions/` を消し、情報の置き方の決まりを改める

  設計の段 5。TLA を除く残りのコメントを、名前・型・検査の失敗文に移して消し、上限を下げる。残すコメントは、ファイルと理由の一覧にしてこのタスクに書く。残った ADR が無ければ `decisions/` を消す。`adr-references` を全番号の拒否にし、`docs/information-management.md` と `docs/enforced-rules.md` を改め、設計の文書を消したら完了とする。

  検査に置き換えられていない判断は、上の二つの ADR 整理タスクに残存理由を記録した 15 件にある。新設・差し替えと番号参照は `adr-references` で拒否する。

  計数器の対象 248 ファイルを棚卸しし、非 TLA の上限の合計を 250 行から 86 行に下げた。以下は上限に残る行の理由。

  | ファイル | 行数 | 理由 |
  | --- | ---: | --- |
  | `Koecho/HostedTestDefaults.swift` | 1 | Foundation が設定ドメイン削除後に空の plist を残す場合がある。 |
  | `Koecho/InputPanelController.swift` | 4 | AppKit の最小サイズが Auto Layout に反映されない条件、SwiftUI のフォーカス解除と表示直後のレイアウトが遅れて起きる条件。 |
  | `Koecho/KoechoApp.swift` | 1 | `MenuBarExtra` の内容が再生成されても共有状態を維持するため、App に状態を置く。 |
  | `Koecho/MenuBarContent.swift` | 2 | LSUIElement アプリの設定窓がメニューを閉じた後に他のアプリの背後に開く場合がある。 |
  | `Koecho/ReplacementRuleEditView.swift` | 1 | 空欄を自動削除すると未確定の日本語入力を失う場合がある。 |
  | `Koecho/VoiceInputTextView.swift` | 10 | IME 中の subview 追加で文字が重複する条件、marked text 編集への再入とロック前に確定する理由、確定後に必要なダークモードの文字色、first responder の設定時期、幅ゼロの挿入矩形、layer 更新で下線描画を通らない条件、標準メニューが既存選択を変える副作用。 |
  | `KoechoTests/InputLevelMeterAccessibilityTests.swift` | 1 | SwiftUI が公開する Objective-C selector とアクセシビリティ protocol 適合の違い。 |
  | `KoechoTests/InputPanelControllerConfirmTests.swift` | 3 | NSHostingView が管理する subview の制約と、テストホストで `orderOut` が first responder を解除しない挙動。 |
  | `KoechoTests/InputPanelControllerScriptTests.swift`、`KoechoTests/InputPanelControllerTests.swift` | 各 1 | AppKit が同じ marked range を再試行し続けるとスタックがあふれる理由。 |
  | `KoechoTests/VoiceInputTextViewTests.swift` | 1 | hosted test でアプリのアクティブ化を抑制しているため、OS の key-window 通知を代用する。 |
  | `KoechoUITests/HistoryLoadProtectionUITests.swift` | 1 | XCTest が開いているメニューを開き直す挙動を座標クリックで避ける。 |
  | `Packages/KoechoKit/Sources/KoechoCore/Array+Move.swift` | 1 | 標準の移動操作に見える API は SwiftUI に依存し、Core の import 制約に触れる。 |
  | `Packages/KoechoKit/Sources/KoechoCore/ModifierTapDetector.swift` | 3 | 公開 API の契約として、呼び出し側がタイマーを管理する責務と時刻の基準を定める。 |
  | `Packages/KoechoKit/Sources/KoechoCore/ReplacementEngine.swift` | 20 | 公開 API の契約として、UTF-16 位置の写像、編集順、候補の重なりとゼロ幅の扱い、共有境界の選択、プレビューの戻り値の座標と内容を定める。置換の初期化子は、元の本文に対応する検証済みで重複しない一致範囲を受け取り、生成した本文を再検索せずに適用する。途中の書記素境界への丸めと生成範囲の分割で失う情報、正規表現の選択順で長い一致が隠れる理由も残す。 |
  | `Packages/KoechoKit/Sources/KoechoCore/ScriptRunner.swift` | 5 | 起動完了前の無効 PID、継承した環境変数によるマイク許可要求、閉じたパイプの SIGPIPE、dispatch source の cancel handler が動く条件、子の EOF を待たずに停止するための非ブロッキング読み取り。 |
  | `Packages/KoechoKit/Sources/KoechoCore/ShortcutKey.swift` | 1 | 空の Data とキー不在を区別する既存の保存契約。 |
  | `Packages/KoechoKit/Sources/KoechoCore/SpeechLocale.swift` | 3 | SpeechAnalyzer が異なる形式で返す locale 識別子を正規化して比較する理由。 |
  | `Packages/KoechoKit/Sources/KoechoPlatform/AudioInputExclusiveAccess.swift` | 2 | 公開 API の契約として、認識前にレベル計測を停止し、認識による取り込みの停止後に解放する順序を定める。 |
  | `Packages/KoechoKit/Sources/KoechoPlatform/AudioInputLevelMonitor.swift` | 3 | AUHAL にデバイスを指定できる時期と、リアルタイム I/O callback で禁止される処理。 |
  | `Packages/KoechoKit/Sources/KoechoPlatform/HistoryStore.swift` | 2 | 大文字小文字を区別しないボリュームでは旧パスと新パスが同じファイルになりうる。 |
  | `Packages/KoechoKit/Sources/KoechoPlatform/SpeechAnalyzerEngine.swift` | 2 | 取り消しに応答しない OS の準備処理を待つと停止が滞る理由と、ノード側の tap format 指定の効果。 |
  | `Packages/KoechoKit/Sources/KoechoPlatform/SpeechAudioCapture.swift` | 2 | 入力機器のリサンプリングに依存せず client format を選び、capture 間でリサンプリング状態を共有しない理由。 |
  | `Packages/KoechoKit/Sources/KoechoPlatform/SpeechModelVerificationCache.swift` | 2 | 解放済みモデルもインストール済みと報告される場合があり、再起動や空き容量不足でファイルが消える。 |
  | `Packages/KoechoKit/Tests/KoechoCoreTests/ScriptRunnerTests.swift` | 2 | `pwd -P` と Foundation でパスの解決結果が異なる事情と、非同期コマンドの標準入力に対する POSIX shell の挙動。 |
  | `Packages/KoechoKit/Tests/KoechoPlatformTests/SpeechPreparationSuspension.swift` | 1 | 取り消しで復帰しない OS 待ちを代用する fixture。 |
  | `examples/fm-textfmt.sh` | 1 | 初回利用前に Apple のライセンスへ手動で同意する手順。 |
  | `scripts/human-review.sh` | 2 | shell の計数器が数えるコード行。引数個数の `$#` と、抑制を検出する正規表現の `#`。 |
  | `scripts/testdata/source-rule-violations/SR10/Concurrency.swift` | 2 | 検査入力。修飾名の途中に trivia がある場合を検出し、コメントだけに出るトークンを誤検出しないことを確かめる。 |
  | `scripts/verify.py` | 4 | Foundation が残す空 plist、Python 3.9 の 0 件時の終了値、Swift Testing のレポート方式、xcodebuild による test host への環境伝播。 |
  | `scripts/xcstrings_key_order.swift` | 1 | Xcode が文字列カタログのキーを `localizedStandardCompare` 順で出力する。 |

  計数から除外される指令も維持した。Python と shell の起動用 shebang、`Packages/KoechoKit/Package.swift` のツール版、`Packages/KoechoKit/Tests/KoechoPlatformTests/HistoryStoreTests.swift` の大小文字を区別するイメージでも同じ契約を確認するための `CHANGE-VERIFY:`。カウンターの fixture に埋め込んだコメント文字列は、検査の入力として維持した。

- [x] Preview の起動ごとに、設定ファイルが `~/Library/Preferences` に残らないようにする

  Preview でアプリを起動するたびに、`com.ryotapoi.Koecho.preview-<UUID>` の suite を作る（[起動の種類](../Koecho/KoechoApp.swift#L28)）。終わった後に中身は消えるが、空の plist が `~/Library/Preferences` に残り、12/17〜19 の 3 日で 73 個溜まった。Markhop は同じ問題を、suite の名前を一時フォルダの中の絶対 path にして、plist を一時フォルダへ書かせて直した（Markhop の 61716d5。CFPreferences は相対の名前のとき home の固定を無視する）。同じ方法が使えるかを確かめて直し、Preview を何度起動しても `~/Library/Preferences` に `com.ryotapoi.Koecho.preview-*.plist` が増えなければ完了とする。今ある分を消すのも、このタスクに含める。

- [ ] （本人確認）コメント整理後のアプリテストと履歴保護 UI テストを確認する

  `check` のアプリテスト全件と、専用アプリでの `history-ui-tests` 2 件が実行され、合格したら完了。専用アプリのビルド後、macOS が「Enable UI Automation」の本人認証を求め、履歴保護 UI テストは開始前にタイムアウトした。レビュー修正後のアプリテストも 2 回とも IDE セッションの準備で止まり、共有の XCTest サービスが本人認証を待っていることを確認した。認証には Mac の利用者の応答が必要。

### 症状が出たら調べる

症状がまた起きたときに、ログを集めて調べる。症状が出るまでは着手しない。

- [ ] 話しても音声入力がしばらく反応しなくなる原因を調べる

  利用中に、話しても途中表示が出ない状態が10秒ほど続き、その後また入るようになることがある。カーソル移動やキー入力の後に認識器を作り直す間は、音声の取り込みを止め、古い認識が終わるのを最大1秒待つ。作り直しを待つ間は途中表示も出さない。ただ、10秒はこの待ち時間より長く、原因は分かっていない。今の認識器のログは保存されない種類（info）で出ているため、後から調べられない。 [認識器の作り直し](../Packages/KoechoKit/Sources/KoechoPlatform/SpeechAnalyzerEngine.swift#L523)

  「認識器の作り直しの経過を、後から読めるログに残す」で入れたログを、次に起きたときに集める。原因が分かり、直すかどうかと直す場所を決めたら完了とする。

- [ ] 起動直後に初めてメニューバーのアイコンを押すと、メニューが落ちたりずれたりする原因を調べる

  2026-12-18、Xcode から起動した開発版で、起動後に初めてアイコンを押したときに 2 回、異常が起きた。1 回目はアプリが落ち（`~/Library/Logs/DiagnosticReports/Koecho-2026-12-18-140155.ips`、`EXC_BREAKPOINT`）、もう 1 回は普段使いの Koecho のアイコンの位置にメニューが出た。2 回目以降のクリックと、Xcode からの再起動の後は正常だった。落ちた記録のスタックは、`NSStatusItem` がメニューの窓を作る途中の AppKit の内部だけで、Koecho のコードを含まない。メニューは SwiftUI の `MenuBarExtra` で作っている。Xcode を通さず起動した検証版では、同じ操作で起きなかった。普段使いの版（Release）でも起きるか、Xcode からの起動か、2 つの Koecho を同時に起動したことに限られるかを確かめる。Koecho の側で避けられるかと、避けるかどうかを決めたら完了とする。

### 改善

- [ ] （承認待ち）ScriptRunner のキャンセルテストで PID の書き込み完了を待つ

  優先度は通常。シェルが PID を書くために作ったファイルを、テストが書き込み前に読むことがある。PID を取得できず、プロセスの停止を検証する前にテストが失敗し、Package テストの再実行が必要になった。[キャンセルテスト](../Packages/KoechoKit/Tests/KoechoCoreTests/ScriptRunnerTests.swift#L300)

  マーカーファイルが PID の書き込みより先に見える条件でも、テストが PID を取得し、TERM を処理する場合と無視する場合の両方で、キャンセルしたプロセスが消滅することを確認できれば完了とする。

- [ ] 以下の箇所を形式検証で仕様化するかを決める

  箇所ごとに仕様化するかを決め、する箇所はタスクとして追加したら完了とする。

  - 音声認識エンジンの開始・停止・取消・再生成（`SpeechAnalyzerEngine`）：開始・停止・取消・失敗がどの順番で重なっても、マイクの排他取得（`AudioInputExclusiveAccess`）が必ず解放されるか、停止・取消の後に古い回の認識結果が本文へ届かないか。v2.1.1 の2件のモデルが置いているエンジンの前提（停止がすぐ戻ることも遅れることもあり、結果が後から届くこともある）が正しいかを確かめる、下の層のモデルにもなる。
  - クリップボードの退避と復元（`ClipboardPaster`）：連続貼り付けや取消の後に元のクリップボードへ戻る条件を、さらに形式検証するか判断する。後からコピーした内容の保護は [クリップボードのモデル](../specs/input-panel/Pasteboard.tla) で扱い、復元の確認と書き込みに割り込むコピーは v2.1.1 の別タスクで調べる。
  - 形式検証以外の手段で足りると見込んでいる箇所。修飾キーのダブルタップ判定（`ModifierTapDetector`）は状態が少ないため全遷移を表にしたテストで足りる。置換・組み込みテキスト操作・UTF-16 の位置計算は、Swift にコードを直接検証できる実用的な道具がないため、生成した入力を実コードに当てるテストが向く。履歴の読み込み保護と設定の正規化は、動く主体が1つなので単体テストで扱う。音量ダッキングは、パネル内で音声を有効にしても音量を下げず、無効にしても戻さない今の動きが望ましいかという仕様の判断で、決めたら単体テストで固める。

- [ ] マイクの接続や既定のマイクが変わったときに、止まった音声入力の再開を試すかを決める

  優先度は低い。認識器の再生成で音声入力の準備に失敗した後は、次の編集か、パネルで音声をオフにしてからオンにする操作で再開する。マイクが外れていた場合などは、マイクが戻っても利用者が操作するまで音声入力は止まったまま。一定の秒数ごとに再開を試す方法は採らないと決めた。マイクの接続や既定のマイクが変わった通知を受けたときだけ再開を試せば、直る見込みがあるときだけ試せる。macOS がその通知をどの場面で出すかを確かめ、入れるかを決めたら完了とする。入れる場合は、[編集中の音声モデル](../specs/input-panel/VoiceLocalFinalization.tla)に再開の契機として足す。

- [ ] 日本語の変換中に話したとき、音声をどう見せるかを決める

  今は、変換中に届いた音声の確定結果を本文に入れずに待たせ、変換の終了後に確定した語の後ろへ入れる。変換中は途中表示も出さない。組み込み操作・手動スクリプト・パネルの確定は、始めた時点で変換を確定してから本文を扱うため、音声と動きが揃っていない。待たせる形は、変換中に本文を書き換えると入力メソッドの変換範囲がずれるおそれへの対策として選ばれ、見せ方としては検討されていない。そのおそれは隔離テストでしか確かめておらず、実際の日本語入力で起きるかは未確認。[音声の反映](../Koecho/VoiceInputCoordinator.swift)

  利用者が版前確認（v2.2.1 の v221-15）で今の動きを見て、不自然だと判断した。案として、音声の確定結果が届いた時点で変換を確定し、その後ろに音声を入れる（スクリプトと同じ）形が挙がっている。その場合、確定する時点（確定結果か途中結果か）と、候補を選んでいる途中で確定されることの扱いも決める。

  見せ方を利用者と決め、変える場合は実装タスクを追加し、変えない場合は理由を書いたら完了とする。

- [ ] ショートカットの重複を分かりやすく表す

  同じキーを複数の操作に割り当てられ、Settings には重複しているキーと操作名の一覧だけを出している。どの操作がキーを受け取るかは、操作ごとの受付条件（言語切替は編集中だけなど）で変わり、並びどおりではないため、利用者には分かりにくい。利用者は、割り当てようとした時点で重複を弾くほうがまだよいと考えている。ただし、弾く操作をどう作るかは難しい。[競合の欄](../Koecho/InputPanelShortcutConflictSection.swift)

  重複を設定時に弾くか、許したまま分かりやすく見せるかと、その見せ方を利用者と決め、実装タスクを追加したら完了とする。

- [ ] 自動置換の仕様を検討し直す

- [ ] 日本語の変換中は、置換ルールの一致を表示しない

  変換中の文字に置換ルールが一致すると、アクセントカラーの下線を引いている。今の macOS では日本語入力の下線も同じ色・位置に出るため見分けられず、確定前の文字に一致を示すこと自体も不要と利用者が判断した。変換中は一致の下線を描かず、確定した後の本文だけに置換を当てる（Auto-replace オフなら候補を示す）。変換中に一致の下線が出ないことをテストで確かめたら完了とする。

- [ ] カーソルを移動したあとに話すと、前の発話の続きとして句読点が付かないようにする

  音声入力の途中で、入力した文字列の先頭へカーソルを移してから話すと「。こんにちは」のように先頭へ句読点が入る。認識器が直前の発話の続きとして区切りを付けていると見ている。今の実装は、キー入力の後と、未確定の音声を本文に取り込むカーソル移動の後にだけ認識器（transcriber）を作り直す。確定済みの本文の中でカーソルを移すだけでは作り直さない。[カーソル移動](../Koecho/VoiceInputCoordinator.swift#L225)

  キー入力やカーソル移動をした時点で、前の発話の文脈は引き継がなくてよいと利用者が判断した。カーソル移動でも認識器を作り直し、その後の最初の発話の先頭に、前の発話から続く句読点が付かないようにする。キー入力の後にも同じ症状が出るかを実機で確かめ、出るなら合わせて直す。実機で、カーソル移動の後とキー入力の後の発話の先頭に句読点が付かないことを確かめたら完了とする。

- [ ] 置換ショートカットで、同じ置換候補の検索を重ねて行わない

  優先度は通常。置換ショートカットを1回押すと、置換候補の検索が置換前の同じ本文で2回、置換後の本文でも2回走る。置換前は、`replaceSelection` で検索した後、`replaceOccurrences` が本文とルールの一致を確かめてから同じ検索をやり直す。置換後は、本文の書き換えが `onDisplayTextChanged` 経由で候補を再表示し、続けて `replaceOccurrences` も再表示する。本文の長さ × ルール数に比例する検索が約2倍になる。[置換](../Koecho/ReplacementService.swift#L117) · [本文変更の通知](../Koecho/InputPanelController.swift#L496)

  検証のための再検索を除くか、置換後の再表示をどちらかに寄せる。クリック経路（候補を表示してから時間が経って押される）でも、本文とルールの一致を確かめた後の再検索が要らないかを先に確かめる。置換1回で、置換前と置換後の検索がそれぞれ1回になり、置換結果と候補の再表示が変わらないことをテストで確かめたら完了とする。

- [ ] verify-koecho の所有記録が書きかけで残っても、後片付けできるようにする

  優先度は通常。`prepare` は所有記録 `owner.json` を作ってから中身を書く。その間に中断すると空のファイルが残り、以後は `require_owner` が JSON の読み込みで失敗して `cleanup` が所有を解放できず、`prepare` も所有記録があるので止まる。戻すには `.tmp/verify-koecho/owner.json` を手で消すしかなく、その手順はどこにも書かれていない。[所有記録の作成](../.agents/skills/verify-koecho/scripts/session.py#L98)

  所有記録を一時ファイルに書いてから置くか、壊れた所有記録を `cleanup` で解放できるようにする。空の所有記録が残った状態から `cleanup` と次の `prepare` が成功することをテストで確かめたら完了とする。

- [ ] 履歴の UI テストで出る「メインスレッドで呼ぶと UI が固まりうる」警告を調べる

  優先度は低い。`scripts/verify.py history-ui-tests` の結果（xcresult の `runtimeWarnings`）に、「This method should not be called on the main thread as it may lead to UI unresponsiveness.」が 2 件出る（macOS 27.3。テストは合格）。警告の文には呼び出し元が書かれておらず、アプリ側か UI テストの実行側かは確かめていない。どの呼び出しが出しているかを xcresult から特定し、アプリのコードなら直す。テスト側の仕組みなら、そう確かめて消す。原因を特定し、直すか消すかを決めたら完了とする。

- [ ] クリップボードのモデルと Swift で、更新番号を記録する順序を揃える

  優先度は低い。[クリップボードのモデル](../specs/input-panel/Pasteboard.tla)は貼り付け本文を書いた後に更新番号を記録するが、Swift は `clearContents` の返値を記録してから本文を書く（[記録の位置](../Packages/KoechoKit/Sources/KoechoPlatform/ClipboardPaster.swift#L114)）。製品の動きは変わらないが、モデルの到達例（CopyLostAfterRecording）やコメント・`specs/input-panel/links.tsv` を読む人が、今の Koecho で同じコピー消失が起きると取り違えうる。Swift で外部のコピーが消えうる隙間は、退避から `clearContents` までの間にある。

  モデルで守りたい性質（後からコピーした内容を消さない）が Swift の実際の隙間を覆うなら説明を改め、覆わないならモデルの順序を Swift に合わせる。モデル・コメント・対応表が Swift の順序と食い違わず、全件の TLC が通り、`verified-inputs.sha256` を更新したら完了とする。

- [ ] 言語管理シートのテストが出す `@State` の警告を消す

  優先度は低い。[言語管理シートのテスト](../KoechoTests/InputPanelLanguagesTests.swift)の `recognitionLanguageDisplaysFollowEntry` が、表示していない `LanguageManagementSheet` の `downloadLocale` と `releaseLocale` を直接呼ぶ。その中で `@State operations`（[宣言](../Koecho/VoiceInputSection.swift#L189)）を読み書きするため、アプリテストを実行するたびに「Accessing State<Dictionary<String, LanguageOperation>>'s value without being installed on a View」という警告が 8 件出る（テストは合格し、製品の挙動は変わらない）。新しい警告がこの 8 件に紛れて気づきにくく、テスト内では `operations` への書き込みが捨てられるため、二重解放を防ぐ条件（`operations[key] != .releasing`）も確かめられていない。

  警告が出なくなり、二重解放を防ぐ条件がテストで確かめられたら完了とする。状態を View の外に移すか、テストでシートを表示して操作するかは、直す人が選ぶ。直すのに要る以上のもの（同じ規則の新しい写し、そろえ続ける状態、回避のための分岐など）が増えるなら、取り込まない。

### ヘッドレス E2E テスト

- [ ] ヘッドレスの E2E テストの方針を決める

  ヘッドレスの範囲で、入力パネルの操作から確定・貼り付けまでを通して確かめる E2E テストを、OS 連携などのモックを大胆に作って書けるようにすることを検討している。

  要件の1つは、テストが実際のキー入力を受けないこと。今の hosted test は実際の入力パネル（`.nonactivatingPanel` で `canBecomeKey` が true）を `makeKeyAndOrderFront` で表示するため、テスト用のパネルが前面アプリを切り替えずに key になり、テスト中に打たれた実キーを本文に受け取りうる。v2.2.1 の作業中、全件テストで本文に余分な文字が入り、再実行で合格する失敗が少なくとも4回あり、原因は未特定のまま。この経路から来たかは確かめていない。製品のパネル設定にテスト用の分岐を足す直し方は採らない。[パネル](../Koecho/InputPanel.swift#L12) · [パネルの表示](../Koecho/InputPanelController.swift#L125)

  モックで置き換える境界、key window が要るテスト（キャレットの表示など）の扱い、既存の hosted test から移す範囲を決め、実装タスクを追加したら完了とする。
