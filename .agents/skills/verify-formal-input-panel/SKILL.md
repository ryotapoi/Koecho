---
name: verify-formal-input-panel
description: Koecho の入力パネルで、確定・取消・音声停止・スクリプト・貼り付け・開き直し・クリップボード復元の受付や順序、本文編集中のキー入力・カーソル移動・音声結果・認識器再生成の関係を変えるときに、合意済みの仕様を TLC とアプリのテストで検証する。
---

# 入力パネルの形式検証

規則は [入力パネルのモデル](../../../specs/input-panel/InputPanel.tla)、[編集中の音声モデル](../../../specs/input-panel/VoiceLocalFinalization.tla)、[クリップボードのモデル](../../../specs/input-panel/Pasteboard.tla) にある。過去の照合は [書き直し前の照合で確認した不一致](#書き直し前の照合で確認した不一致) を参照する。

[ADR 0040](../../../decisions/0040-input-panel-transitions.md) はモデルと実装の対応の保ち方を定める。以下は現在の実装を照合する入口。

| モデルの動作 | Swift の遷移と作用の入口 |
| --- | --- |
| `OpenWithHotkey`、`HotkeyDuringPaste`、`OpenDeferred`、`Escape` | `InputPanelState.transition` と `InputPanelController.showPanel`・`cancel`。ホットキーは `KoechoApp`、宛先の追跡は `ForegroundApplications`、開閉と選択テキストの取得は `PanelLifecycleManager` |
| `ToggleTargetPin` | `InputPanelController.togglePasteTargetPin` と `ForegroundApplications`。編集時に確定ボタンに表示している外部アプリを固定し、再操作で解除する |
| `Edit`、`MarkJapanese`、`DeleteSpeech` | `VoiceInputTextView.shouldChangeText`・`setMarkedText` が `InputPanelState.transition` の `edit`・`markJapanese`・`deleteSpeech` を通る。本文変更後には `discardRestoredInput` が貼り付け失敗からの復元状態を更新する |
| `ProtectPreview` | キー入力・カーソル操作が `VoiceSessionState.transition` の `protectPreview` に入る。ローカル確定の範囲と IME はテキストビューが持つ |
| `ChangeRecognition`、`FinishSwitch`、`Speak`、`DeliverSpeech`、`LateSpeech` | `AppState.changeRecognition` が `InputPanelState` の `changeRecognition` に入る。切替は `VoiceInputCoordinator` の停止開始・完了、通知は `speak`・`deliverSpeech` と `VoiceSessionState.transition` を通る。旧回の結果は認識器の所有元とセッションで区別する |
| `NoTarget`、`Confirm`、`FinishConfirmStop`、`Collect` | `InputPanelController.confirm`・`completeConfirmation` と `InputPanelState.transition`。宛先と自動スクリプトを受付時に固定し、進行中の認識切替を含む音声停止を待つ |
| `SelectScript`、`ShowPrompt`、`StartManual`、`FinishManualStop`、`FinishManual`、`FinishAuto`、`LateScript` | `AppState.selectAutoRunScript`、`ScriptExecutionService.execute`、`InputPanelController.applyAutoRunScript` が `InputPanelState.transition` を通る。実行前後の識別子は遷移で検査する |
| `ActivatePasteTarget`、`SendPaste`、`FinishPaste`、クリップボードの復元 | `InputPanelState.finishPaste`、`InputPanelController.pasteAndRecord`、`KoechoPlatform/ClipboardPaster.swift`・`CGEventClient.swift`。前面化とキー送信は既存のサービスが行う |
| `EditorAction`、`ReceivePreview`、`ReceiveFinal`、`ReceiveStale`、`StartRestart`、`ActivateRestart`、`FinishRestart` | `VoiceInputTextView` の編集・カーソル通知、`VoiceSessionState.transition` と `VoiceInputCoordinator.restartTranscriberIfNeeded`。再生成の要求・開始・セッション起動の通知・完了を区別する。起動は `SpeechAnalyzerEngine` の `voiceInputDidActivateRestart` 通知、結果の受付は `VoiceInputCoordinator` の delegate |
| `VoiceOff`、`VoiceOn` | 再生成失敗後の `InputPanelController.toggleVoiceInput` と `VoiceInputCoordinator.disableEngine`・`switchEngine`。オフで旧認識器を停止し、オンで同じ本文と現在の挿入位置から新しい認識器を開始する |

## 守る規則

| 規則 | 破れたときの害 | 検査名 |
| --- | --- | --- |
| ① 結果待ちのまま本文を集めない。確定結果で未確定表示を同じ位置で置き換え、削除を尊重し、日本語変換を確定する。停止中、同じ発話について空の確定結果が届いたら、利用者が本文に取り込んだり編集したりしていない途中表示を除く。結果が届かなければ、最後に表示されていた途中表示を残す。音声入力をオフにするか言語を切り替えて、その停止中に確定結果が届かなければ、最後に表示されていた途中表示を本文に残す。利用者が途中表示を本文に取り込んだら、取り込んだ時点で動いていた認識器から届く確定結果は、編集中でも確定の後でも捨て、取り込んだ文字を残す。 | 発話の末尾や変換中文字が失われ、発話が重複したり削除した本文が戻ったりし、認識器が撤回した途中表示が貼り付く | `SpeechPreserved`、`PreviewReplacedInPlace`、`EmptyFinalRespectsEdits`、`ConfirmStopWaitsForSwitch`、`SwitchStopKeepsShownPreview`、`CapturedPreviewIgnoresFinal` |
| ② 前の回の語・認識結果・宛先を持ち込まない | 新しい本文が書き換わり、前の宛先に送るおそれがある | `PreviousRoundIsolated`、`SpeechOwnedByRound`、`PreviousRoundTargetUnchanged` |
| ③ 処理結果が出たら入力可能か閉じた状態に戻る | 処理中のまま操作できなくなる | `ReturnsToInput` |
| A 確定操作を受け付けた時点で宛先を固定し、⌘V の送信前にそのアプリの前面化を要求する。送信の直前にそのアプリが前面であることを確かめ、前面でなければ送らずに貼り付けの失敗とする | ピンで固定した宛先が無視される、音声停止やスクリプトの待機中に宛先が変わる、または前面化が拒まれて、別のアプリに本文が届く | `DestinationChosenAtConfirm`、`PasteTargetAtConfirm`、`RetryRestoresBeforeScript` |
| 宛先がないときの確定操作では本文全体を保持する | 宛先を選び直す前に本文の一部が失われる | `NoTargetPreservesBody` |
| C 閉じるまでは Esc で取り消せる | 取り消した本文を送ったり履歴に残したりする | `CancellationHonored` |
| D 確定中は編集・手動実行・認識切替・自動スクリプト選択と、表示中のパネルへのホットキーでの再確定を受け付けない | 確定したはずの本文や処理が途中で変わり、同じ本文が二重に貼られる | `EditingLocked`、`ManualExcluded`、`RecognitionLocked`、`ScriptSelectionLocked`、`OneSend` |
| E 送信せずに貼り付け処理が終わったときは、加工前の本文をエラー付きで同じ回の編集画面に戻す | 元の本文を失ったり再確定で二重に加工したりする | `RetryRestoresBeforeScript` |
| F 1回の確定から最大1回だけ送る | 同じ本文が二重に貼られる | `OneSend` |
| G 古いスクリプトの結果と後片付けを捨てる | 新しい本文や実行中のスクリプトが壊れる | `ScriptOwnedByRound` |
| H 自動スクリプトの選択は確定時点で固定する | 意図しない加工が走る | `ScriptFixedAtConfirm` |
| I 自動スクリプト失敗時は加工前の本文を戻す | 元の本文を失ったり失敗した結果を送ったりする | `AutoFailureSafe` |
| J 自動復元の直前に、貼り付け用の書き込み後に記録したクリップボードの更新番号と現在の番号を比較し、一致しない場合は復元しない。 | 番号の記録後に利用者がコピーしたデータを、比較で変更を検出したにもかかわらず失う | `RestoreSkipsChangedClipboard` |
| 貼り付け待ちの開く操作は1件にまとめ、成功後に開く。失敗時は前の回に戻る | 新しい入力が消えたり、連打で開く操作が重なったり、開く要求が失われたりする | `NoOpenDuringPaste`、`SinglePendingOpen`、`DeferredOpenRecorded`、`PendingOpenCompletes`、`RetryRestoresBeforeScript` |
| モデルの状態が定めた型と上限に収まる | 意図していない状態を探索結果に含める | `TypeOK` |

### クリップボードで受け入れる競合

- 貼り付け用の本文を書いてから ⌘V を送るまで（更新番号を記録するまでの間を含む）に別のアプリがコピーすると、その内容が Koecho の本文の代わりに貼り付け先へ貼られる場合がある。
- 貼り付け用の本文を書いてから更新番号を記録するまでの間に別のアプリがコピーすると、そのコピーの更新番号を記録し、後の自動復元でその内容が消える場合がある。
- 復元直前の確認から復元完了までの間にされたコピーは保持できない場合がある。

### 本文編集中の音声

ローカル確定は、キー入力やカーソル移動で、表示中の未確定音声を本文に取り込むことを指す。本文を集めてパネルを確定する操作は上の規則①を参照する。ローカル確定した音声を削除しても、取り込んだ時点の認識器から届く確定結果は後続区間も含めて捨てる。パネル確定、Voice オフ、言語切替の停止待ちにも同じ規則を適用する。[ADR 0039](../../../decisions/0039-discard-results-from-captured-recognizer.md)

| 規則 | 破れたときの害 | 検査名 |
| --- | --- | --- |
| 入力単位ごとにキー入力・ローカル確定・受け付けた確定結果を一度ずつ反映する。利用者の編集・削除を尊重し、別々の入力なら同じ言葉も両方残す | 入力が消える、二重に入る、消した文字が戻る | `BodyFollowsEdits`、`PreviewResumes` |
| ローカル確定から再開まで途中結果を表示しない | 取り込んだ言葉が再び未確定表示され、入力位置に紛れ込む | `PreviewSuppressed`、`WaitFollowsEvents` |
| ローカル確定の時点で動いていた認識器から届く途中結果・確定結果は、本文・表示・待ちのどれにも反映しない。ローカル確定の時点で進行中の再生成は取りやめ、その完了は使わない。新しい認識器は、ローカル確定の後に始めた再生成で動く | 取り込んだ言葉が確定結果としてもう一度入る、または取り込んだ認識器が動き続けて音声が入らなくなる | `StaleSpeechHidden`、`ResumeNeedsNewSession`、`BodyFollowsEdits`、`WaitFollowsEvents` |
| 同じ回で、ローカル確定の後に始まった再生成の成功、または新しい認識器から本文向けの確定通知が先に届いたことで表示を再開する。空の確定通知も待ちを解く。失敗・未応答・前の回の完了では待ち続ける | 再生成が成功しても途中の文字が見えない、または再開条件を満たす前に表示される | `WaitFollowsEvents`、`PreviewResumes` |
| 音声入力の再設定または開始に失敗したら資源を解放し、編集操作まで待つ。次のキー入力か実際のカーソル移動で再試行し、原因が続けばエラーを再表示する。Voice がオフの間は開始せず、オンに戻したときは本文と挿入位置を保持して新しいセッションを開始する | 操作なしでマイクを開いたり、本文を残したまま音声入力へ戻れなくなったりする | `RecoveryFollowsEvents`、`BodyFollowsEdits` |

編集中の操作を変更したら、`VoiceInputTextView.shouldChangeText`・`didChangeText`・`setSelectedRanges` から `InputPanelController.handleTextChanged`・`handleTextViewCreated` を通る通知と、本文・未確定表示を書き込む `finalizeVolatileText`・`insertFinalizedText`・`setVolatileText` を照合する。再生成は要求・エンジンの待機点・応答の処理を順に確認する。

## 実行と判定

Java、Python 3、[TLA+ v1.7.4](https://github.com/tlaplus/tlaplus/releases/tag/v1.7.4) の `tla2tools.jar` を使う。jar の既定パスは `~/.local/share/tlaplus/1.7.4/tla2tools.jar`。別の場所は `TLAPLUS_JAR` で指定する。`verify.py` が SHA-256 を照合する。TLC が開くローカルソケットを sandbox が拒む場合は、このコマンドを sandbox 外で実行する。

```sh
python3 specs/input-panel/verify.py
```

ログを保持する場合は、新しいディレクトリを `--logs .tmp/verification/formal-input-panel/<run>` で指定する。各ケースのモデル・設定・ログを保存し、状態探索の作業データは一時ディレクトリで破棄する。2回分の探索を含むため、一括検査には環境によって10分以上かかる。通常ケースがすべて `PASS`、故障が `DETECTED`、到達例が `REACHED`、コマンドが終了コード 0 で成功。故障と規則の対応は [verify.py](../../../specs/input-panel/verify.py) にある。既知の反例を除外する設定はない。失敗を通すために規則やモデルを弱めない。

反例は、ログに出た操作と待ちの順をモデルの注記から Swift の入口・応答待ち・書き込みへ照合する。実コードで通れる経路は対象となるアプリのテストで確認し、実コードでは通れない経路はモデルと前提を確認する。変更した振る舞いに応じた実行確認は [Verification](../../../docs/verification.md) に従う。

アプリ側で重複確定の防止を確認する場合は、未使用の run 名で実行する。モデルでは同じ送信操作から一回限りの制約を外して違反を検出する。Swift 側では次のテストが確定操作の連打を扱う。

```sh
scripts/verify.py app-tests --run formal-panel-confirm --only 'KoechoTests/InputPanelControllerTests/repeatedConfirmWaitsForFinalSpeech(initialText:)'
```

本文編集中の表示再開をアプリ側で確認する場合は、次の既存テストを使う。カーソル移動で未確定音声を取り込んだ後に再生成が成功し、同じ文字列の途中結果を表示する経路をモックで確認する。形式検証の `RestartStartedAfterLocal` がこの順を扱う。

```sh
scripts/verify.py app-tests --run formal-voice-restart --only 'KoechoTests/VoiceInputCoordinatorTests/restartTranscriberSuccessAllowsRepeatedVolatileSpeech()'
```

再生成失敗後にキー入力、未確定表示のないカーソル移動、Voice のオフ→オンで復帰する経路は次のテストで確認する。形式モデルは `KeyRetryAcceptsFinal`、`CursorRetryAcceptsFinal`、`VoiceToggleAcceptsFinal` で新しい確定結果までの到達を調べる。

```sh
scripts/verify.py app-tests --run formal-voice-recovery --only 'KoechoTests/InputPanelControllerTests/editingRecoversFromRestartPreparationFailure(action:)'
```

書き直し前に、検査の前提と限界の範囲で下記の不一致を除いて3モデルの動作が製品コードと一致することを確認した commit は `95085b536dbddaa7fb9d96c2d1007bf6a46fcd27`。この照合で差分を調べた起点はパネル・クリップボードで `b7b4b673a3dba36d653752bb01ffc64907fab227`、本文編集中の音声で `01eb0ad4ef35949b1294436490b44144d4e614b4`。仕様変更・独立点検・確認済み commit の更新は `formal-verification` の `references/maintain.md` に従う。

## 書き直し前の照合で確認した不一致

以下の記録は上記の commit に対するもの。書き直し後の5件の照合結果は、v2.1.2 リリース前の [backlog の照合記録](https://github.com/ryotapoi/Koecho/blob/8dcf270eea4038f3f309140d8476e92565a9892f/backlog/backlog.md#L58-L84) にある。

- 認識切替の停止中に手動スクリプトを受け付けると、当時のアプリは先行停止を待たず実行を始める。スクリプトが先に終わった場合、旧認識器の結果が本文へ入る経路がある。モデルは先行停止を待つ。 [手動スクリプトが進行中の認識停止を待つ](https://github.com/ryotapoi/Koecho/blob/8dcf270eea4038f3f309140d8476e92565a9892f/backlog/backlog.md#L64-L66)
- 通常の本文編集中に途中表示を全削除した直後、旧認識器の結果の受け付けが終わる前に同じ音声区間の確定結果が届くと、当時のアプリは結果を本文に挿入する。モデルは削除を保持する。実際の認識器でこの通知順が起きるかは未確認。 [通常の本文編集中も、削除した発話を同じ区間の確定結果で戻さない](https://github.com/ryotapoi/Koecho/blob/8dcf270eea4038f3f309140d8476e92565a9892f/backlog/backlog.md#L68-L72)
- 手動スクリプト中、当時のアプリは音声入力・言語のショートカットと自動スクリプトの選択を受け付ける。モデルはこの間の変更を扱わない。 [手動スクリプト中に受け付ける操作をモデルとそろえる](https://github.com/ryotapoi/Koecho/blob/8dcf270eea4038f3f309140d8476e92565a9892f/backlog/backlog.md#L74-L76)
- 途中表示を本文に取り込んだ後に、取り込んだ時点で動いていた認識器の確定結果が届くと、当時のアプリは編集中なら本文に加え、確定の後なら取り込んだ文字を置き換える。モデルはどちらでも捨てる。当時のアプリは認識器ごとに結果を区別しておらず、ローカル確定の時点で進行中の再生成も取りやめない。 [取り込んだ途中表示と同じ発話の確定結果を、二重に入れない](https://github.com/ryotapoi/Koecho/blob/8dcf270eea4038f3f309140d8476e92565a9892f/backlog/backlog.md#L78-L80)
- 当時のアプリは前面化の要求の結果を確かめずに ⌘V を送る。モデルは送信の直前に宛先が前面かを確かめ、前面でなければ貼り付けの失敗とする。 [前面のアプリが貼り付け先でなければ ⌘V を送らない](https://github.com/ryotapoi/Koecho/blob/8dcf270eea4038f3f309140d8476e92565a9892f/backlog/backlog.md#L82-L84)

## 検査の前提と限界

- 最大2回のパネル（各1回の確定）、または同じパネルで最大2回の確定を検査する。各回に本文編集・日本語変換の開始・発話・認識切替・自動スクリプト選択・追加入力欄の表示・手動実行開始を合わせて2操作まで。1回のパネル・1回の確定では3操作を許し、発話・日本語変換・自動スクリプトを重ねる。宛先の候補は外部アプリ2個、前面は外部アプリか Koecho、スクリプトは2個または「なし」、認識の切替は各回1回。
- 発話1区間について、短い未確定表示を末尾まで含む確定結果で置き換える場合、削除、重複を扱う。停止中に同じ発話の空の確定結果が届く場合と、確定結果が届かず停止が終わる場合を区別する。確定結果が届かなければ、音声入力のオフや言語切替が先に終わる場合はその完了時に本文へ取り込み、確定が停止を待つ場合は確定時に取り込む。自動スクリプトのために途中表示を内部で本文へ移す場合と、利用者が本文に取り込んだり編集したりする場合も区別する。受け取れる結果と表示済みの本文の保持を調べる範囲であり、文字列の整形、発話の照合方法、認識器の出力品質は実装側で検証する。停止、スクリプト、貼り付けは結果を返すか時間切れになると仮定する。
- ピンがあればそのアプリを、なければ確定の受付時に前面の外部アプリを選ぶ。ピンなしで Koecho が前面の場合は、パネルを開いたときも含めた今回の最新の外部アプリを使い、候補がなければ編集状態でエラーを表示する。ピンは次の回には引き継がない。`PinnedTargetWithDifferentForeground` はピン先と異なる外部アプリが前面の状態での確定受付に到達する。`ignore-pinned-target` はその場面でピンを無視して前面アプリを選ぶ故障を検出する。前面アプリを取得できない場合や、通知の到達前に前面アプリを取得する場合はアプリのテストで扱う。
- `resample-target` は閉じる時点で宛先を選び直す故障、`activate-new-foreground` は別のアプリの前面化を要求する故障を検出する。`send-without-front-check` は前面を確かめずに送る故障を検出する。前面化は成功するか、拒まれて前面が変わらない。`RefusedActivationRestores` は宛先の前面化が拒まれ、前面が変わらないまま貼り付けが失敗する経路を示す。`FocusChangeBeforeSendRestores` は前面化が成功した後、送信前に宛先から前面が変わって貼り付けが失敗する経路を示す。どちらも送信せず、加工前の本文を戻す。前面の確認と ⌘V の送信は一つの処理として表し、その間に前面が変わって ⌘V が別のアプリに届く競合は受け入れる。macOS の前面化、キーの配送、相手アプリでの挿入は実機で確認する。送信前に判明した終了を既存のエラーに渡す処理はアプリとパッケージのテストで扱う。
- 旧貼り付けによる宛先の上書きは、通常時は貼り付け完了まで次のパネルを開けないため到達しない。その保護を外す `stale-paste-target` で宛先を単独で検査する。
- クリップボードは貼り付け2回と外部コピー2回を別モデルで調べる。退避の確認から貼り付け用の本文の書き込み成功までは一つの処理として表す。その書き込みと直後の更新番号の読み取りを分け、番号は文字列と独立した書き込みの識別で表す。`overwrite-new-copy` は復元前に読み取った番号が記録と不一致でも復元する故障を検出する。`ExternalCopyAvailableForPaste` と `RecordedCopyAvailableForPaste` はそれぞれ番号の記録後・記録前の外部コピーが ⌘V の送信時に先頭にある経路を示す。キーの配送と貼り付け先が読み取る時刻はモデルの対象外。
- `CopyLostAfterRecording` と `CopyLostAfterCheck` はそれぞれ番号の記録前・復元確認後に割り込んだコピーが消え、元の内容に戻る経路を示す。公開 AppKit API には更新番号が一致する場合だけ全体を置き換える操作がない。モデルは先頭の内容に絞り、消去後にコピーされた場合の追加・書き込み失敗を、そのコピーが先頭に残る状態で表す。失敗の条件や項目全体は OS の保証として扱わない。[macOS での観測](../../../docs/platform-observations.md#macos-2721-でのクリップボード復元)
- 本文編集中の音声は最大2回の入力、各回でキー入力・ローカル確定・確定通知・編集・削除を合わせて最大3件、再生成開始は最大2件を調べる。途中結果は代表2語とし、各入力の識別は文字列と独立させる。本文はトークン列とし、代表のカーソル移動は先頭と末尾を使う。実際の AppKit の編集範囲・UTF-16・IME・置換・句読点調整は対象外。
- 再生成の要求と開始・新しい認識器の起動・完了を分け、同じ回に同時に進む再生成本体は1件とする。ローカル確定の時点で動いていた認識器の結果は、新しい認識器が起動するまで届きうる。新しい認識器の結果は、再生成の完了より先に届きうる。音声入力の準備失敗ではセッション起動を通知せず、新しい認識結果を受け付けない。エンジンは `restartPreparationFailed` で次のキー入力またはカーソル移動を待つ。失敗後の Voice 切替は、ローカル確定した本文が残り未確定表示がない場面に絞り、停止と新規開始をそれぞれ一つの動作で表す。前の回で始まった再生成の応答は新しい回でも遅れて届く。再生成の開始・応答、認識結果の到着を強制しない。要求の抑制や並行要求を断る実装の細部、別欄・言語切替・停止中の処理、OS が同じ音声を再配信するかどうかは対象外。
