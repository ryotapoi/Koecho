---
name: verify-formal-input-panel
description: Koecho の入力パネルで、確定・取消・音声停止・スクリプト・貼り付け・開き直し・クリップボード復元の受付や順序を変えるときに、合意済みの仕様を TLC とアプリのテストで検証する。
---

# 入力パネルの形式検証

規則と対応する処理は [入力パネルのモデル](../../../specs/input-panel/InputPanel.tla) と [クリップボードのモデル](../../../specs/input-panel/Pasteboard.tla) の注記にある。現行との差は [backlog](../../../backlog/backlog.md#形式検証-修正) を参照する。

| 変更する箇所 | 照合する処理 |
| --- | --- |
| `Koecho/KoechoApp.swift`・`PanelLifecycleManager.swift` | `handleSingleTap`・`handleDoubleTap`・`togglePanel`・`show`・`clearState` の開閉、本文、宛先 |
| `Koecho/InputPanelController.swift` | `showPanel`・`confirm`・`finalizeVoiceInput`・`applyAutoRunScript`・`cancel`・`pasteAndRecord`・`restorePanelAfterPasteFailure`・`showPanelAfterTargetTermination`・`selectLanguage`・`toggleVoiceInput`・`configurePanelCallbacks` |
| `Koecho/InputPanelContent.swift`・`InputPanelToolbar.swift`・`InputPanelScriptStrip.swift`・`PromptInputView.swift`・`VoiceInputTextEditor.swift`・`VoiceInputTextView.swift`・`ReplacementService.swift` | 本文の編集・変換・削除、ボタン、メニュー、追加入力、手動置換の受付 |
| `Koecho/VoiceInputCoordinator.swift`・`Packages/KoechoKit/Sources/KoechoPlatform/SpeechAnalyzerEngine.swift` | `stopEngine`・`switchEngine`・`disableEngine`・`suspendInput`・`finalizeRemainingVolatile`・`finishSuspension`・`resetState`・`voiceInput(didFinalize:)`・エンジンの `stop` と `startResultTask` |
| `Koecho/ScriptExecutionService.swift`・`Packages/KoechoKit/Sources/KoechoCore/ScriptRunner.swift` | `execute`・`runAutoScript`・`startExecution`・`cancelExecution`・`run` の終了・失敗・時間切れ |
| `Packages/KoechoKit/Sources/KoechoPlatform/ClipboardPaster.swift`・`CGEventClient.swift` | `paste`・`restoreClipboard`・`simulatePaste` の宛先、送信、復元 |

## 守る規則

| 規則 | 破れたときの害 | 検査名 |
| --- | --- | --- |
| ① 結果待ちのまま本文を集めない。確定結果で未確定表示を同じ位置で置き換え、削除を尊重し、日本語変換を確定する | 発話の末尾や変換中文字が失われ、発話が重複したり削除した本文が戻ったりする | `SpeechPreserved`、`PreviewReplacedInPlace` |
| ② 前の回の語・認識結果・宛先を持ち込まない | 新しい本文が書き換わり、前の宛先に送るおそれがある | `PreviousRoundIsolated`、`SpeechOwnedByRound`、`PreviousRoundTargetUnchanged` |
| ③ 処理結果が出たら入力可能か閉じた状態に戻る | 処理中のまま操作できなくなる | `ReturnsToInput` |
| A 閉じた時点で決めたアプリにだけ送る | 別のアプリに本文が届く | `PasteTargetAtClose` |
| C 閉じるまでは Esc で取り消せる | 取り消した本文を送ったり履歴に残したりする | `CancellationHonored` |
| D 確定中は編集・手動実行・認識切替・自動スクリプト選択と、表示中のパネルへのホットキーでの再確定を受け付けない | 確定したはずの本文や処理が途中で変わり、同じ本文が二重に貼られる | `EditingLocked`、`ManualExcluded`、`RecognitionLocked`、`ScriptSelectionLocked`、`OneSend` |
| E 貼り付け失敗で加工前の本文をエラー付きで戻す | 元の本文を失ったり再確定で二重に加工したりする | `RetryRestoresBeforeScript` |
| F 1回の確定から最大1回だけ送る | 同じ本文が二重に貼られる | `OneSend` |
| G 古いスクリプトの結果と後片付けを捨てる | 新しい本文や実行中のスクリプトが壊れる | `ScriptOwnedByRound` |
| H 自動スクリプトの選択は確定時点で固定する | 意図しない加工が走る | `ScriptFixedAtConfirm` |
| I 自動スクリプト失敗時は加工前の本文を戻す | 元の本文を失ったり失敗した結果を送ったりする | `AutoFailureSafe` |
| J クリップボード復元で新しいコピーを保持する | 利用者が後からコピーしたデータを失う | `NewCopyPreserved` |
| 貼り付け待ちの開く操作は1件にまとめ、成功後に開く。失敗時は前の回に戻る | 新しい入力が消えたり、連打で開く操作が重なったり、開く要求が失われたりする | `NoOpenDuringPaste`、`SinglePendingOpen`、`DeferredOpenRecorded`、`PendingOpenCompletes`、`RetryRestoresBeforeScript` |
| モデルの状態が定めた型と上限に収まる | 意図していない状態を探索結果に含める | `TypeOK` |

## 実行と判定

Java、Python 3、[TLA+ v1.7.4](https://github.com/tlaplus/tlaplus/releases/tag/v1.7.4) の `tla2tools.jar` を使う。jar の既定パスは `~/.local/share/tlaplus/1.7.4/tla2tools.jar`。別の場所は `TLAPLUS_JAR` で指定する。`verify.py` が SHA-256 を照合する。TLC が開くローカルソケットを sandbox が拒む場合は、このコマンドを sandbox 外で実行する。

```sh
python3 specs/input-panel/verify.py
```

ログを保持する場合は、新しいディレクトリを `--logs .tmp/verification/formal-input-panel/<run>` で指定する。各ケースのモデル・設定・ログを保存し、状態探索の作業データは一時ディレクトリで破棄する。一括検査は通常数分以内。通常ケースがすべて `PASS`、故障が `DETECTED`、到達例が `REACHED`、コマンドが終了コード 0 で成功。故障と規則の対応は [verify.py](../../../specs/input-panel/verify.py) にある。既知の反例を除外する設定はない。失敗を通すために規則やモデルを弱めない。

反例は、ログに出た操作と待ちの順をモデルの注記から Swift の入口・応答待ち・書き込みへ照合する。実コードで通れる経路は対象となるアプリのテストで確認し、実コードでは通れない経路はモデルと前提を確認する。変更した振る舞いに応じた実行確認は [Verification](../../../docs/verification.md) に従う。

アプリ側で重複確定の防止を確認する場合は、未使用の run 名で実行する。モデルでは同じ送信操作から一回限りの制約を外して違反を検出する。Swift 側では次のテストが確定操作の連打を扱う。

```sh
scripts/verify.py app-tests --run formal-panel-confirm --only 'KoechoTests/InputPanelControllerTests/repeatedConfirmWaitsForFinalSpeech(initialText:)'
```

製品コードとの完全な一致を確認済みとする commit はまだない。比較の起点は `b7b4b673a3dba36d653752bb01ffc64907fab227`。比較の起点を移す場合も、一致を確認した commit と区別する。仕様変更・独立点検・確認済み commit の更新は `formal-verification` の `references/maintain.md` に従う。

## 検査の前提と限界

- 最大2回のパネル（各1回の確定）、または同じパネルで最大2回の確定を検査する。各回に本文編集・日本語変換の開始・発話・認識切替・自動スクリプト選択・追加入力欄の表示・手動実行開始を合わせて2操作まで。1回のパネル・1回の確定では3操作を許し、発話・日本語変換・自動スクリプトを重ねる。宛先は2個、スクリプトは2個または「なし」、認識の切替は各回1回。
- 発話1区間について、短い未確定表示を末尾まで含む確定結果で置き換える場合、削除、重複を扱う。認識器が本文を返さないことも表す。受け取れる結果と表示済みの本文の保持を調べる範囲であり、文字列の整形、発話の照合方法、認識器の出力品質は実装側で検証する。停止、スクリプト、貼り付けは結果を返すか時間切れになると仮定する。
- 宛先は閉じる時点で外部から与える。前面の確認と ⌘V の送信の間に切替を許し、仕様側では切替に伴い送信の許可を失わせる。macOS でこの保護を実現する手段、宛先がない場合、キーの配送と相手アプリでの挿入は実機側で確認する。
- 旧貼り付けによる宛先の上書きは、通常時は貼り付け完了まで次のパネルを開けないため到達しない。その保護を外す `stale-paste-target` で宛先を単独で検査する。
- クリップボードは貼り付け2回と外部コピー2回を別モデルで調べる。書き込みの識別によって後からのコピーを保護する約束を検査する。所有確認と復元の間への割り込みは故障として扱う。⌘V を送る前の外部コピーが貼り付け本文に影響することは仕様上許容する。
