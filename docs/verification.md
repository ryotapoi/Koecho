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
| `specs/input-panel/` のモデル入力 | 上の `check` に含まれる `formal` 段を確認し、更新された `specs/input-panel/verified-inputs.sha256` を入力と同じコミットに含める。 |
| 履歴保護の `KoechoUITests` | 上の gate に加え `scripts/verify.py history-ui-tests --run <run>` |
| SwiftUI の表示・レイアウト | 該当する上記 gate に加え、適切な `#Preview` があり `RenderPreview` を使える場合は描画を確認する。局所確認に限られる場合は未確認の見た目を報告する。 |

振る舞いの変更や bug fix に unit test / regression test を追加できない場合は、理由と未検証範囲を報告する。必須 gate を実行できず、代替証拠でも裏付けられない High-risk 変更は完了扱いにしない。

High-risk にはディクテーション制御、テキスト編集・確定の lifecycle、UserDefaults の永続化・マイグレーション、OS との接続部、外部スクリプト実行、並行性の変更を含む。

## 形式検査の記録を更新する

`check` の `formal` 段は、`specs/input-panel/` で追跡されている全ファイル（`links.tsv` を含み、記録自身を除く）のパスと作業ツリーの内容を、全件検査に成功したときのハッシュと照合する。新しい入力は先に Git の追跡対象に加える。記録と一致すると TLC を省略し、`result.json` に「通した入力と同じ」と残す。不一致で `specs/input-panel/` に未コミットの変更があれば、自動で全件を検査して記録を更新する。

コミット済みの入力で「通した記録が無い」と出た場合は、`scripts/verify.py formal --run <未使用のrun名>` で全件を検査して記録を更新する。その後に `check` を再実行する。全件検査の上限は既定で 40 分。失敗、時間切れ、実行中の入力変更があった場合は、原因を解消してから再実行する。

`source-rules` 段は毎回、[対応表](../specs/input-panel/links.tsv) を TLA+ の `Next` と Swift の宣言・遷移イベントに照合する。

## コメント行数の上限を更新する

`check` の `comment-budget` 段は、Git が追跡する Swift・Python・shell・TLA の作業ツリーを [ファイルごとの上限](../scripts/testdata/comment-budget.golden) と照合する。新しいファイルは先に Git の追跡対象に加える。表にないファイルの上限は 0 行。TLA は上限を超えた場合に失敗する。ほかの対象ファイルは、削除した分だけ表の上限も下げる。shell は先頭行の shebang を除き、`#` を含む物理行をすべて数える。

[Xcode 操作](xcode.md#cli-の保存済み入口)に従って `DEVELOPER_DIR` で版を選んでから更新する。

```sh
scripts/verify.py comment-budget --update
```

更新で上限は下がる。超過が一つでもあれば更新は失敗し、表の内容を保つ。減らしたコメントと上限表の差分を同じコミットに含める。行数が同じになる入れ替えは検出できない。

## 実画面と OS 連携

自動 gate で確かめられず、実際の画面操作でしか確かめられない振る舞い（OS との接続部の `LiveCGEventClient`、`HotkeyService`、`ClipboardPaster` の実 OS 側、`InputPanel` の窓設定、`LSUIElement`、entitlement など）を変えた Change は、[verify-koecho](../.agents/skills/verify-koecho/SKILL.md) で専用検証アプリを観測・操作できる範囲を agent が確かめる。verify-koecho が届かない確認は、共通の `~/.config/agents/principles/test-verification-policy.md` に従い、その作業と同じ差分で backlog に `（本人確認）` タスクとして足す。固定の確認項目は置かない。

Change は該当する自動 gate と、この確認または `（本人確認）` タスクの追加で完了する。Change Workflow や Orchestrator は本人確認待ちで停止しない。

## 制約と例外

- Xcode 操作は [xcode.md](xcode.md) に従う。必須 gate を実行できない場合は未実行として報告する。
- hosted test（`KoechoTests`）では、App の初期 `AppState` / `Settings` を、設定を読み込む前に起動ごとの専用 `suiteName`（`com.ryotapoi.Koecho.hosted-tests-<UUID>`）へ隔離し、通常版の `.standard` は使わない。各テストでは引き続き factory / mock を使い、UserDefaults を扱う fixture は専用の `suiteName` で隔離して自分の domain のみ後片付けする。
- hosted test の初期 HistoryStore は起動ごとの専用一時ディレクトリへ隔離し、通常版の保存先解決・旧履歴移行を行わない。各履歴テストも専用ディレクトリを注入する。起動時 purge はテスト中は抑止される。自動起動 suite は Settings 構築前に launch UUID・exact suite・host identity を所有記録へ保存し、正常終了時に自分の domain を削除する。CLI run は記録を evidence に保持し、host 停止後に残存 domain のみ回収する。中断後の明示回収は [xcode.md](xcode.md) に従う。所有不明の過去 domain、通常版、別 run の domain は一括削除しない。
- 音声認識の OS / hardware 連携は unit test で実送信せず、注入した engine や mock までを検証する。実動作は [実画面と OS 連携](#実画面と-os-連携) に従って確かめる。
- SPM module を使う Preview は事前 build が必要。
- app test が hang / timeout した場合は、再実行前に残留した test process / test host app を確認する。中断した run に由来すると確認できる process だけを終了し、再実行結果で判断する。

## テストの配置と隔離

- マイク、権限、子プロセス、クリップボードなどの外部依存は、factory と mock を注入するか失敗時の動作をテストする。UI 近傍のテストも `TestSupport` の factory と mock を使い、global singleton に依存しない。
- 設定テストの UserDefaults は各 fixture 専用の `suiteName` を使い、自分の domain だけを後片付けする。nil 相当の保存値は該当 Settings の既存方式に合わせ、`Data()` sentinel と `removeObject` を混在させない。
- menu や selector 周辺のロジックは、SwiftUI の見た目だけに頼らず、対象メソッドと状態遷移を直接検証する。JSON や Foundation 型を使うテストファイルでは `import Foundation` を明示する。
