# プラットフォーム調査時に参照する観測

現在のコードから復元できず、同じ切り分けを繰り返さないために残す既存の観測記録。環境が記録されていない項目はOS・Xcodeの版と再現条件が不明であり、現在のSDKでも成立する制約とは断定しない。

## SwiftUI / AppKit の再調査

次の症状を調べるときに、当時の回避策を候補として使う。今回の文書移行で再実測したものではない。

| 当時の症状・注意点 | 切り分け・回避策 | 適用範囲 |
| --- | --- | --- |
| SwiftUI の `Scene` に `onAppear` を適用できないケースがあった | ウィンドウの初期同期を `View` 側の lifecycle または明示 callback へ置く | OS/SDK/具体的なScene型は旧記録にない |
| macOS の `contextMenu` preview が不要な空白を作ることがあった | `NSViewRepresentable` で preview を持たない menu を組む案 | 現在の HistoryView は SwiftUI contextMenu を使う。この観測を理由に一律置換しない。発生環境は不明 |
| `@MainActor` initializer の default argument が actor isolation と衝突することがあった | default 値の生成を呼び出し側または適切な factory に分ける | compiler版と元の宣言は旧記録にない |
| `import Speech` により `Speech.Settings` とアプリの設定モデルの名前が曖昧になりうる | `KoechoCore.Settings` など module 修飾を使う | SwiftUI の Settings scene とも型名が重なるため、曖昧な参照で確認する |
| macOS 26 時代に Swift Testing の `@available(macOS 26, *)` と `@Test` macro の相性問題があった | 当時はテスト内の runtime guard を使った | macOS 27 を下限とする現テストには旧availability対処は不要。具体compiler版は不明 |

MenuBarExtraの状態所有、Settings前面化の待機、IME編集中の空行削除、`draw(_:)` と `wantsUpdateLayer` の関係は、それぞれの実装の理由コメントに残している。

## macOS 27.3 での履歴 UI テストの警告

macOS 27.3（26C62）と Xcode 27.3 で `scripts/verify.py history-ui-tests --run <未使用のrun名>` を実行すると、2 件のテストが合格し、xcresult の `runtimeWarnings` に「This method should not be called on the main thread as it may lead to UI unresponsiveness.」が各テストで 1 件出た。

履歴の警告ダイアログを待つ間に XCTest が専用アプリのアクセシビリティ階層を取得した。警告を引き起こしたメインスレッドの呼び出し経路は `XCTElementSnapshotRequest` → `AXUIElementCopyHierarchy` → `NSMenu._openForInspection` → `_NSAppleMenu.updateMenu` → `LSSharedFileListItemCopyResolvedURL` → `SecCodeCopySigningInformation` → `SecTrustEvaluateIfNecessary` だった。この経路に Koecho 側のフレームはなく、アプリ側は外側の `NSAlert.runModal()` で待機していた。ダイアログ検索を `firstMatch` に絞っても再現したため、既存の検査と診断収集をそのまま使う。

件数や発生経路が変わったら、同じコマンドで再現し、run の `test-summary.json` と `tests.xcresult` の各テストの警告スタック・診断ログを照合して、発生プロセスと操作を確かめ直す。他の macOS 版は未確認。

## macOS 27.2.1 でのクリップボード復元

公開 AppKit API には、期待する `changeCount` と一致する場合だけクリップボード全体を置き換える操作がない。`clearContents()` は既存内容を消去し、`writeObjects(_:) -> Bool` は項目の追加結果を返す。現在の Koecho は貼り付け用の `clearContents()` が返す更新番号を記録してから、`setString` で本文を書く。別プロセスは退避と消去の間、消去と本文書き込みの間、復元直前の確認と消去・書き込みの間にもコピーできる。[NSPasteboard](https://developer.apple.com/documentation/appkit/nspasteboard) [changeCount](https://developer.apple.com/documentation/appkit/nspasteboard/changecount)

本文を書いた後に更新番号を読む当時の実装を、macOS 27.2.1（26B131）の固有名のクリップボードを使った同期実験で確認した。貼り付け用の消去が番号2を返し、本文の書き込み直後に別プロセスがコピーした。Koecho はそのコピーの番号3を記録した。復元直前にも3を読み、一致したためコピーを消去して退避内容を戻した。別の同期実験では、復元直前の確認後かつ消去前のコピーが消えた。消去後かつ退避内容の書き込み前のコピーは残り、復元側の `writeObjects` は `false` を返した。遅延復元と貼り付け失敗直後の復元で同じ結果を観測した。これらは当該環境での観測で、貼り付け先の読み取りやキーの配送は実験の対象外。

## macOS 26 での Speech / Audio 観測

- `AssetInventory.assetInstallationRequest(supporting:)` は内部で reservation を作ったため、別途 `reserve()` を呼ぶ必要はなかった。モデルが利用可能なら request は `nil` だった。モデルの状態を調べるときは、`installedLocales` の列挙だけで判断せず、status / installation request の結果を確認する。
- `release(reservedLocale:)` は予約解除であり、即時のファイル削除ではなかった。解除後も `DictationTranscriber.installedLocales` に残ることがあり、予約・利用可能性とディスク上の存在を同一視できなかった。再起動やディスク逼迫でモデルファイルが削除される場合もあった。現在の cache / release 実装にもこの理由をコメントしている。
- `AVAudioEngine.inputNode` へアクセスした後で `kAudioOutputUnitProperty_CurrentDevice` を設定すると、非既定デバイスの tap callback が呼ばれないケースを観測した。当時は内部routingが更新されないと解釈し、レベルメーターで AUHAL を採用した。後に `withAudioUnit` を通せば設定できたので、非既定deviceでは常に AVAudioEngine が使えないという一般的制約にはしない。現在の音声認識は、既定のマイクも選んだマイクも `AudioQueue` で録音する。
- 既定の入力が Bluetooth ヘッドセットのとき、`AVAudioEngine.inputNode` へアクセスするだけでヘッドセットが通話用に切り替わる。続けて別のマイクを `kAudioOutputUnitProperty_CurrentDevice` に設定しても、約 0.5 秒後に既定の入力へ戻された（macOS 27.3.1、MM-BTSH73BK、9 回中 9 回）。開始は `-10868` で失敗するか、ヘッドセットのマイクで録音する。`AudioQueue` に `kAudioQueueProperty_CurrentDevice` を設定すると、ヘッドセットは再生用のまま、選んだマイクだけを録音できた。
- ヘッドセットのマイクは、`AudioQueue` では開始から約 1.06 秒で最初の 0 でない音が届き、それまでは完全な 0 が届いた。`AVAudioEngine` では最初のバッファまで 1.91〜1.98 秒かかった（macOS 27.3.1、MM-BTSH73BK）。
- 止めてから再生用に戻るまでは、`AudioQueue` では約 2.6 秒、`AVAudioEngine` では 0.53〜0.79 秒だった。録音が止まると、coreaudiod は復帰を 2 秒後に予約する（`HFP shim Requesting Reconfigure output device to Best sample rate After 2sec`）。`AVAudioEngine` では停止の 9 ミリ秒後に、録音していたプロセスから `BTUnifiedAudioDevice: kBluetoothAudioDevicePropertyFormat request 1 ->0` が出て、予約を待たずに通話の回線が切れた。この property は公開 SDK のヘッダにない。
- `AudioQueue` を止めた直後に、同じヘッドセットの出力の `kAudioDevicePropertyNominalSampleRate` を、選べる最大の値（44.1kHz）に設定すると、2 秒の予約が取り消され、0.21〜0.29 秒で再生用に戻った（macOS 27.3.1、MM-BTSH73BK。ほかのプロセスがマイクを使っていなかった 11 回すべて）。ほかのプロセスが録音中は、設定は成功を返すが通話用のままで、その録音は途切れなかった。
- マイクを指定せず既定の入力で開いた `AudioQueue` は、止めた後も約 2 秒、自分のプロセスがマイクを使い続ける。上の設定は「録音中」と同じく無視され、復帰まで約 4 秒かかった。`kAudioQueueProperty_CurrentDevice` で同じマイクを指定すると、止めた直後に離した。
- 通話用のまま消音したときは、この設定から 40〜150 ミリ秒後に解除すると、通話用の消音は残らなかった。解除しなかった回は残った。
- `AudioQueue` を止めて 0.1〜0.5 秒後、通話用のまま開き直すと、約 0.3 秒で最初の 0 でない音が届いた。再生用に戻った後では約 1 秒かかった。
- 当時のAUHALの手順は、Enable IO（element 1 input）→ Disable IO（element 0 output）→ device設定 → output format設定（element 1 output scope）→ AudioBufferList確保 → input callback設定 → initialize → start。変更時は現行 `AudioInputLevelMonitor` と対象SDKを照合する。

この節の観測日は旧記録にない。macOS 27の再検証結果ではなく、過去の切り分けの入口である。APIの現在の型・シグネチャ・列挙値はSDKとコードで確認する。

## Bluetooth ヘッドセットの通話用モード

2026-12-31、macOS 27.3 と Xcode 27.3 で、AirPods Pro と MM-BTSH73BK を使って観測した。

- マイクを使い始めると、出力は再生用から通話用に切り替わる。音量は再生用と通話用で別に保存される。再生用は要素 1・2、通話用は要素 0 で設定でき、「要素 0 を設定できるか」で今のモードが分かる。
- 通話用の音量は約 15 段階で、5% は無音になった。
- 消音も再生用と通話用で別に保存される。通話用のまま消音して離すと、次に通話用へ切り替わったとき、どのアプリが使っていても無音になる。再生用に戻った後に消音を解除しても、通話用の消音は消えない（MM-BTSH73BK で確認）。
- `AVAudioEngine` の録音を止めると、約 0.34 秒で通話の音声が切れ、0.53〜0.79 秒で再生用に戻った。この間に消音を解除すると、通話用にも残らない（MM-BTSH73BK で 9 回）。
- 同じヘッドセットの入力と出力は別の機器として見える。`kAudioDevicePropertyRelatedDevices` は 2 つを結び付けず、UID は最後の `:` より前が同じだった（どちらも MM-BTSH73BK だけで確認）。
- 電源を切って入れ直すと、`AudioDeviceID` は変わり、UID は変わらなかった。下げた再生用の音量は、つなぎ直しても残った（macOS 27.3.1、MM-BTSH73BK で 1 回、2027-01-01）。
- 通話用の音量を 30% に設定すると、切断まで 21 秒間その値のままだった（MM-BTSH73BK で 1 回、2027-01-01）。
- 通話用の音量が入ってから 13〜25 ms 後に、機器側の消音制御に解除（0）、続いて消音（1）が記録され、録音中に消音が残った。Koecho は解除を、coreaudiod は消音を要求していた。0 の書き込み元は記録にないが、macOS が通話用の保存値で解除を上書きしたと考えられる（MM-BTSH73BK で 2 回、2027-01-01）。
- 電源を入れ直した 1 回は、既定の出力先が変わってから 213 ms 後に、macOS が再生用の音量を入れた。直前に Koecho が両方に 0.300 を書いた後に通話用へ切り替わったが、macOS が戻した値は要素 1 が 0.300、要素 2 がフェードの 1 段前の 0.355 だった（MM-BTSH73BK、2027-01-01）。
- マイクを離しても、ほかのプロセスが使っている間は通話用のまま戻らない。システム設定のサウンド画面も、開いているだけでマイクを使う。

## MacBook のクラムシェルモードと本体マイク

- 2026-10-22 のユーザー報告で、本体マイクを選んでも文字起こしできない原因は MacBook のクラムシェルモードだったと判明した。アプリ側では対処しない環境上の制約として扱う。機種の詳細・OS・アプリの版は未記録で、開発環境での再検証は行っていない。

## 語彙・発音モデルの調査

macOS 27での同一音声・同一モデルを使った比較は [カスタム語彙・発音の実験記録](speech-custom-vocabulary-experiments.md) に、環境・生の結果・限界を含めて保存する。
