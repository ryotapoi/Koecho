# Verification

すべての変更でこの文書を参照し、該当する必須 gate と結果を確認する。すべての検証を毎回実行するという意味ではない。

## 毎回の判断と参照先

1. 変更条件を下表に照らし、必要な gate を選ぶ。
2. 変更した振る舞い、既存の証拠で確認できる範囲、今回追加で確認する操作と期待結果を決める。未確認項目があることだけを理由に、無関係な機能確認を追加しない。
3. 成功済みの確認を繰り返すのは、変更・失敗・証拠不足により再確認が必要な場合だけとする。

| 必要になった作業 | 手順の正本 |
| --- | --- |
| build / test / Preview、ログ確認、test host の回収 | [Xcode 操作](xcode.md) |
| 専用検証アプリの起動・撮影 | [verify-koecho](../.agents/skills/verify-koecho/SKILL.md) |

検証方法の選択は共通の `~/.config/agents/principles/test-verification-policy.md` と、下表のプロジェクト固有 gate に従う。

## 必須 gate

| 変更条件 | 必須の確認 |
| --- | --- |
| ドキュメントだけ | build / test / 実行確認は不要。変更した参照・パス・コマンドを repository の実態と照合する。 |
| それ以外のすべての変更（code、test、resource、entitlement、Xcode project / scheme、`Package.swift`、`scripts/`、skill の helper） | `scripts/verify.py check --run <run>` |
| 履歴保護の `KoechoUITests` | 上の gate に加え `scripts/verify.py history-ui-tests --run <run>` |
| SwiftUI の表示・レイアウト | 該当する上記 gate に加え、適切な `#Preview` があり `RenderPreview` を使える場合は描画を確認する。局所確認に限られる場合は未確認の見た目を報告する。 |

振る舞いの変更や bug fix に unit test / regression test を追加できない場合は、理由と未検証範囲を報告する。必須 gate を実行できず、代替証拠でも裏付けられない High-risk 変更は完了扱いにしない。

High-risk にはディクテーション制御、テキスト編集・確定の lifecycle、UserDefaults の永続化・マイグレーション、OS との接続部、外部スクリプト実行、並行性の変更を含む。

## 実画面と OS 連携

自動 gate で確かめられず、実際の画面操作でしか確かめられない振る舞い（OS との接続部の `LiveCGEventClient`、`HotkeyService`、`ClipboardPaster` の実 OS 側、`InputPanel` の窓設定、`LSUIElement`、entitlement など）を変えた Change は、その Change のタスクがある [backlog](../backlog/backlog.md) の `###` グループの最後の `#### 版前の実画面確認` に、確認のタスクを足す。タスクの書き方は `~/.config/agents/principles/finding-disposition.md` のTask list rulesにある `（本人確認）` taskに従い、置き場所だけはこの見出しとする。その見出しがなければ、グループの最後に作る。既存のタスクで確認できる場合はそのタスクにまとめる。実画面の確認はこのタスクだけで行い、固定の確認項目は置かない。

Change は該当する自動 gate とタスクの追加で完了する。Change Workflow や Orchestrator は本人確認待ちで停止しない。追加したタスクは [リリース](release.md#実画面確認) の手順で本人が行う。

## 制約と例外

- Xcode 操作は [xcode.md](xcode.md) に従う。必須 gate を実行できない場合は未実行として報告する。
- hosted test（`KoechoTests`）では、App の初期 `AppState` / `Settings` を、設定を読み込む前に起動ごとの専用 `suiteName`（`com.ryotapoi.Koecho.hosted-tests-<UUID>`）へ隔離し、通常版の `.standard` は使わない。各テストでは引き続き factory / mock を使い、UserDefaults を扱う fixture は専用の `suiteName` で隔離して自分の domain のみ後片付けする。
- hosted test の初期 HistoryStore は起動ごとの専用一時ディレクトリへ隔離し、通常版の保存先解決・旧履歴移行を行わない。各履歴テストも専用ディレクトリを注入する。起動時 purge はテスト中は抑止される。自動起動 suite は Settings 構築前に launch UUID・exact suite・host identity を所有記録へ保存し、正常終了時に自分の domain を削除する。CLI run は記録を evidence に保持し、host 停止後に残存 domain のみ回収する。中断後の明示回収は [xcode.md](xcode.md) に従う。所有不明の過去 domain、通常版、別 run の domain は一括削除しない。
- 音声認識の OS / hardware 連携は unit test で実送信せず、注入した engine や mock までを検証する。実動作は [実画面と OS 連携](#実画面と-os-連携) に従ってタスクにする。
- SPM module を使う Preview は事前 build が必要。
- app test が hang / timeout した場合は、再実行前に残留した test process / test host app を確認する。中断した run に由来すると確認できる process だけを終了し、再実行結果で判断する。

## テストの配置と隔離

- マイク、権限、子プロセス、クリップボードなどの外部依存は、factory と mock を注入するか失敗時の動作をテストする。UI 近傍のテストも `TestSupport` の factory と mock を使い、global singleton に依存しない。
- 設定テストの UserDefaults は各 fixture 専用の `suiteName` を使い、自分の domain だけを後片付けする。nil 相当の保存値は該当 Settings の既存方式に合わせ、`Data()` sentinel と `removeObject` を混在させない。
- menu や selector 周辺のロジックは、SwiftUI の見た目だけに頼らず、対象メソッドと状態遷移を直接検証する。JSON や Foundation 型を使うテストファイルでは `import Foundation` を明示する。
