---
name: verify-formal-input-panel
description: Koecho の音声入力（開始・途中表示・確定結果・認識器の作り直し・停止・取消・失敗）と、本文やプロンプト欄の編集・確定・スクリプト・言語切替との重なりを変えるとき、または入力パネルの操作の受付・貼り付け先・貼り付け・クリップボード復元を変えるときに、合意済みの規則を TLC とアプリのテストで検証する。
---

# 入力パネルの検証

音声入力は、利用者の操作、認識器、時間切れ、認識器の作り直しが重なるので、[音声入力のモデル](../../../specs/input-panel/VoiceInput.tla) を TLC で全数検査する。操作の受付、貼り付け先、スクリプト、貼り付け、クリップボード、本文のどの位置に入るかは、実際のコードへのテストで確かめる。

## 対象か判断する

| 変えるもの | 使う検証 |
| --- | --- |
| `VoiceInputCoordinator`、`VoiceSessionState`、`SpeechAnalyzerEngine` | モデル、「本文の位置」のテスト3つ、`SpeechAnalyzerEngine` ならパッケージのテストも |
| `InputPanelController` の確定・取消・開く処理・`changeRecognition`、`ScriptExecutionService.execute`、`PromptInputView` の編集 | モデルと、下の「受付と貼り付け」のテスト |
| `InputPanelState`、`ForegroundApplications`、`ClipboardPaster` | 「受付と貼り付け」のテスト |
| `VoiceInputTextView` の途中表示と挿入 | 「本文の位置」のテスト。取り込みや確定結果の扱いが変わるならモデルも |

モデルの動作から Swift の入口と遷移イベントを引くには、[対応表](../../../specs/input-panel/links.tsv) を使う。`-` は対応するものがないことを示す。`scripts/verify.py check` は、書いた名前が実在することと、`VoiceSessionState` のイベントに漏れがないことを確かめる。別の動作への取り違えや、動きの中身のずれは検出しない。

## 音声入力の規則

| 規則 | 破れたときの害 | 検査名 |
| --- | --- | --- |
| 音声がオンで編集できる間は、聞き取っているか、準備中か、止まっている理由が見えているかのどれかである | 話しても何も入らず、理由も分からない | `VoiceStateVisible`、`PreviewReturns` |
| 失敗した後は、次の編集かカーソル移動で聞き取りを再開する。操作がなければ再開しない。音声モデルの取得に失敗した後は、編集でも再開しない | 止まったまま戻らない、または操作なしでマイクが開く | `EditRetries`、`RetryNeedsUser`、`DownloadNeedsFreshStart` |
| 話した言葉は一度だけ入る | 同じ言葉が二重に入る | `SpokenOnce` |
| 話した言葉は、話し始めたときの欄に入る | 本文とプロンプトの言葉が入れ替わる | `SpokenField` |
| 消した言葉、前の回の言葉、認識器が取り下げた言葉は入らない | 消した文字が戻る、前の文章が混ざる | `DeletedStaysOut`、`RoundIsolated`、`DiscardedStaysOut` |
| 停止・取消・失敗がどの順で重なっても、停止は終わり、マイクは手放される | マイクが開いたままになる | `MicReleased`、`StopEnds`、`MicEventuallyReleased` |
| 本文への入力・削除・変換かカーソル移動より前に話し、声と判定されていた言葉は、まだ表示されていなければ捨てて聞き直す。認識器を作り直した直後でも同じ | 前に話した言葉が、編集した後の位置に入る | `EditCutsOffHeardSpeech` |
| 確定・手動スクリプト・音声オフ・言語切替の直前に話した言葉と、一度表示された言葉は失われない | 文章の一部が消える | `SpeechKept` |
| 手動スクリプトが失敗したら、プロンプト欄は開いたままで、入った言葉も残る | 指示を書き直すことになる | `FailedManualKeepsPrompt` |

貼り付けやスクリプトの失敗、または貼り付け先がないことを表示している間は、音声の理由はその後ろに隠れる。次の編集で消えて音声の理由に戻り、音声の再開が始まる。この間は、理由が見えているものとして扱う。

`TypeOK` は、モデルの状態が定めた値に収まることを確かめる。規則ごとに入れた誤りは [verify.py](../../../specs/input-panel/verify.py) の `FAULTS`、規則の前提が起きていることを示す例は `WITNESSES` と `TWO_ROUND_WITNESSES` にある。

### 失われてよい言葉

モデルでは次の発話に印（`excused`）を付け、`SpeechKept` から外す。印を付ける場所を増やすのは、規則を弱める変更として扱う。

- 途中表示を欄に取り込んでから、新しい認識器が聞き取りを始めるまでに話した言葉（失われることを受け入れると決めてある）
- 停止を待つ時間（認識の確定と結果の受け取りに、それぞれ最大1秒）が切れたとき、または認識が失敗したときに、まだ表示されていない言葉。表示されていた言葉は残る
- 認識器が空の確定結果で取り下げた言葉、認識器が何も表示せずに飛ばした言葉
- 利用者がパネルを取り消した、または貼り付けが済んだ回の言葉、閉じたプロンプト欄の言葉、成功したスクリプトに渡したプロンプト欄の言葉

## 既知の反例

次の2つは規則を破るが、受け入れると決めてある。理由は、[decisions/](../../../decisions/) にある、作り直す前の認識器の結果を捨てる決定の限界に書いてある。モデルは当たる発話だけを規則から除き、`verify.py` は毎回、除外を外した検査で反例が今も出ることを確かめる。

| 反例 | 除外 | 除外を外した検査 | 除外が隠すもの |
| --- | --- | --- | --- |
| 話した直後、表示される前にプロンプト欄を開くか閉じると、言葉が別の欄に入るか失われる。欄を、最初の結果が届いた時点で決めているため | `crossed` | `known-count-crossed-SpokenField`、`known-count-crossed-SpeechKept` | 同じ発話が別の原因で欄を間違えること、認識器の作り直しで失われること。元の欄に戻ってからも印は残る |
| まだ表示されていない言葉は、編集かカーソル移動で認識器を作り直すと失われる。日本語の変換中の打鍵と変換の確定、文字の削除、プロンプト欄の編集も同じ。音声オフか言語切替の停止中に、途中表示がある欄を編集したときも、その続きの言葉が失われる。前の認識器の結果を捨てるため | `CutOff` | `known-count-cut-off-SpeechKept` | 同じ発話が別の原因で失われること |

動きを変えて反例が出なくなったら、除外と `KNOWN_COUNTEREXAMPLES` の行を消し、除外なしで合格させる。

## 実行と判定

Java、Python 3、[TLA+ v1.7.4](https://github.com/tlaplus/tlaplus/releases/tag/v1.7.4) の `tla2tools.jar` を使う。jar の既定パスは `~/.local/share/tlaplus/1.7.4/tla2tools.jar`。別の場所は `TLAPLUS_JAR` で指定する。TLC が開くローカルソケットを sandbox が拒む場合は、sandbox 外で実行する。

```sh
python3 specs/input-panel/verify.py --logs .tmp/verification/formal-input-panel/<未使用の名前>
```

全件で6〜10分ほどかかる。規則が `PASS`、入れた誤りと既知の反例が `DETECTED`、到達例が `REACHED` となり、終了コード 0 なら成功である。結果は毎回 `statechart` skill で読む。`--logs` の下の検査名のフォルダにある `VoiceInput.tla` と `Check.cfg` を渡す（設定ファイル名が既定と違うので、`--config` で指定する）。規則が破れたときは、最短の経路が得られる。合格したときの状態遷移図は、状態が多いので、発話と操作の上限を小さくしたときだけ得られる。

検査は最初の失敗で止まる。出力の最後の `Error:` の行に、最初に破れた規則が1つだけ出る。同じ変更でほかの規則も破れることがあるので、害は `statechart` の報告で確かめる。報告の「Rules not checked」にある規則は、合格ではなく未確認である。

変更を終えるときは [必須 gate](../../../docs/verification.md) を通し、更新された `verified-inputs.sha256` を同じ commit に含める。

## 対象のコードを変えるとき

1. 対応表から、変えるコードに当たるモデルの動作を特定する。直す場所は、その動作が使う補助定義（`FinishSwitch`、`RequestRestart` など）のことがある。補助定義を直すと、それを使うほかの動作も変わる。
2. モデルが表す動きが変わるなら、先にモデルを直して検査する。`PanelStep` にはパネル側、`RecognizerStep` には認識器側の動きを書く。今ない認識器の仕組みは足さない。
3. 規則を変えるのは、依頼、ADR、backlog などに約束を変えた根拠があるときだけとし、旧文言、新文言、根拠を報告する。
4. 規則、モデルの動き、入れる誤りを変えたら、別の担当に点検させる。
5. コードを変え、下のテストと gate を通す。モデルが新しいコードを表すと確かめたら、「確認した commit」を進める。

検査が失敗したら、出た順序を対応表から Swift の入口、待機、書き込みへたどる。

- 実コードで通れる順序なら、コードの不具合である。通常のテストで再現してから直す。
- 実コードで通れない順序なら、モデルの誤りである。通れない理由をコードで示してから直す。
- 合格させるために、規則を弱めたり、`excused` や除外を広げたりしない。

この手順を通らずにコードが変わった、またはずれが積み重なった疑いがあるときは、`maintain-formal-verification-skill` skill で合わせ直す。

## 受付と貼り付け

| 規則 | テスト |
| --- | --- |
| 各状態で受け付ける操作と受け付けない操作。確定中は、編集、手動実行、認識切替、自動スクリプトの選択、再確定を受け付けない。パネルを閉じるまでは Esc で取り消せる。貼り付け中に開く操作は1件にまとめ、成功後に開く | `allStatesReceiveOnlyTheSpecifiedActions`、`confirmationRejectsEditingAndPanelCommandsDuringSpeechStop`、`escapeWithPromptDuringSpeechStopCancelsConfirmation`、`successfulPasteOpensOnlyOneRequestedPanel` |
| 貼り付け先は確定を受け付けた時点で固定し、ピンがあればそれを使う。送信の直前に前面でなければ送らない | `unpinnedConfirmSamplesFrontmostApplicationBeforeActivationNotification`、`pinnedConfirmKeepsTheRenderedTargetThroughVoiceStopAndAutoScript`、`unpinnedConfirmationDisplaysTheAcceptedTargetUntilCompletion`、`emptyInitialPinCapturesAnExternalApplicationAfterNoTarget`、`emptyInitialPinCanBeRemovedBeforeAnApplicationActivates`、`clipboardPasterDoesNotSendAfterFocusChanges` |
| 貼り付け先がなければ本文を保持する | `confirmWithoutTargetPreservesEditableTextAndAllowsRetry` |
| 1回の確定で送るのは最大1回 | `repeatedConfirmWaitsForFinalSpeech`、`confirmWithoutAutoRunKeepsFinalAndVolatileSpeechInPlace` |
| 貼り付けに失敗したら、加工前の本文をエラー付きで編集画面に戻す | `pasteFailureRestoresScriptInputAndAllowsRetry` |
| 前の回の貼り付けや古いスクリプトの結果と後片付けは、今の回に影響しない | `stalePasteFailurePreservesTheCurrentEditorAndTarget`、`escapeStopsScriptAndOldCompletionCannotClearNextRun` |
| 自動スクリプトは確定時の選択で固定する。失敗したら貼り付けず、加工前の本文とプロンプト欄を残す | `confirmationKeepsAcceptedScriptAndFinalizesIMEAndSpeech`、`autoScriptFailureResumesEditingWithTheSelectedVoiceSetting`、`autoScriptFailureKeepsSpeechInOpenPrompt`、`autoScriptFailurePreservesPromptPreview` |
| 手動スクリプトには、停止の間に届いた言葉も入れた本文、指示、選択範囲を渡す。指示の変換中の文字も確定して渡す。失敗したら、本文と選択範囲、音声が入る位置、開いたままのプロンプト欄と指示を残す | `manualScriptReceivesPromptTextBeingComposed`、`failedManualScriptRestoresSelectionAndSpeechPosition`、`manualScriptReceivesBodySpeechFinishedWhileStopping`、`manualScriptSelectionMatchesBodyAfterSpeechFinishesWhileStopping`、`failedManualScriptKeepsPromptWithSpeechFinishedWhileStopping`、`failedManualScriptKeepsPromptWithoutVoiceUntilEscape` |
| 貼り付けやスクリプトの失敗理由を、音声のエラーより先に表示する | `operationFailureTakesPriorityOverVoiceError` |
| 復元の直前にクリップボードの更新番号が変わっていれば、復元しない | `clipboardPasterRestoresOnlyWithoutAnExternalCopy` |

`InputPanelStateTests` と `ClipboardPasterTests` はパッケージの、ほかはアプリのテストである。

クリップボードの次の競合は、OS に防ぐ手段がないため受け入れる。

- 退避の後、貼り付け用に消去する前に別のアプリがコピーすると、そのコピーは消える場合がある。
- 貼り付け用の消去から ⌘V までに別のアプリがコピーすると、その内容が貼られる場合がある。
- 復元直前の確認から復元完了までのコピーは、残らない場合がある。

## 本文の位置

モデルは本文を文字列で持たず、発話の番号と入る欄だけを扱う。どの位置に入るか、入力した文字が残るかは、`VoiceInputTextViewTests`、`InputPanelControllerTests`、`VoiceInputCoordinatorTests` が確かめる。

```sh
scripts/verify.py app-tests --run <未使用の名前> --only KoechoTests/VoiceInputTextViewTests --only KoechoTests/InputPanelControllerTests --only KoechoTests/VoiceInputCoordinatorTests
```

## 検査の範囲と前提

- Apple 標準と Haas に同じ規則を適用する。Haas は再生成の受付時に旧セッションの音声キューを破棄し、準備済みのモデルで新しい聞き取りを始める。受付時にキューが空になることは `HaasRejectsPreEditAudio` が確かめる。
- 作り直した後、声と判定されていない声だけがあるときは、次の編集で作り直さない。その声は編集後の位置に入りうる。判定までは通常約0.3秒だが、マイクを開き直した時点で小さめの声が続いていると、声が途切れるまで判定されない。打つたびにマイクを開き直すのを避けるため、受け入れる。
- 声の判定は音の大きさと続き方だけを見るので、言葉でない音でも次の編集で作り直す。
- 組み込みのテキスト操作、手動の置換、スクリプトの取り消しは、途中表示か音声のエラーがあるときだけ作り直す。それ以外では、前に話した言葉が操作の後の位置に入りうる。
- 全順序を調べる範囲は、1回の入力で発話3つ・操作5つ、発話2つ・操作6つ、2回の入力で発話2つ・操作5つ。時間をかければ必ず起きることの規則（`StopEnds` など）は、1回・発話2つ・操作3つで調べる。
- 操作に数えるのは、編集、カーソル移動、日本語変換、削除、プロンプト欄の開閉と編集、音声のオン・オフ、言語切替、確定、手動スクリプト、取消。認識器の動きと失敗は数えず、いつでも起きるものとする。
- 認識器の結果は、遅れる、途中表示なしで確定する、空で確定する、確定せずに次へ進む、届かないまま停止が終わる場合を含む。認識器の中で待つ結果は2つまで。
- 停止、スクリプト、貼り付けは、結果を返すか時間切れになるとする。OS の認識器が同じ音声をもう一度返す場合は扱わない。
- 停止は、結果が残っていても時間切れで終わりうるものとする。このため、停止を待たずに打ち切る誤りは、特定の操作の停止だけで起きると、モデルでは時間切れと区別できない。届いた結果を受け取ってから捨てる誤りは検出する。スクリプトに渡した値もモデルにはないので、残った言葉がスクリプトにも渡ったかは確かめない。停止中に届いた結果が入り、スクリプトにも渡ることは、確定・手動スクリプト・オフ・言語切替それぞれのアプリのテストで確かめる。
- 前の作り直しが後から終わる動き（`EndOldRestart`）は、どの回のものかを区別しない。前の回の停止やマイクの取得が後から終わる動きは扱わない。実コードは番号で照合する。
- 空の本文での確定は扱わない。
- プロンプト欄を開く操作と、音声の宛先がプロンプト欄に変わる時点は、同時に起きるものとする。実際は画面の更新を挟むので、その間に届いた結果の扱いは調べていない。
- 扱わないもの：文字列と位置、句読点の調整、置換、音量の調整、マイクの切り替え、音声モデルの取得の進み具合、パネル以外の画面。
- 音声モデルの取得に失敗したときに編集で再試行しないことは、モデルでは `no-model`、実コードでは `modelDownloadFailureWaitsForFreshStart` が確かめる。

## 確認した commit

モデルが製品コードを表すと確認した commit は `524f58ab87d047281484a2d17a265d13d0f069fa`。
