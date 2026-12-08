---
name: verify-koecho
description: Koecho の macOS メニューバー・入力パネル・Settings・OS連携を、専用検証アプリで実際に確認する必要があるとき、またはその検証環境を調べるときに使う。専用署名ビルドの起動、識別、自動操作、証拠保存、後片付けを行う。通常の build・test・Preview だけでは使わない。
---

# Koecho の実画面検証

## 使用する条件

[検証の正本](../../../docs/verification.md)で実画面・実環境確認が必要になったときに、対象操作だけを選んで使う。通常の build / test / Preview の手順は [Xcode 操作](../../../docs/xcode.md)を使う。機能マップの全件確認、Custom Script の実行、再ビルド後の権限維持試験を各変更に追加しない。

[機能マップ](features/README.md)から対象を選び、観測した操作に証拠を付ける。build・起動・doctor の成功と実画面操作の成功は分けて記録する。

## 正本と隔離の限界

作業開始時に repository の AGENTS.md と [検証の正本](../../../docs/verification.md)を読む。変更条件ごとの必須 gate は正本に従い、このスキルで置き換えない。Xcode は [Xcode MCP 操作](../../../docs/xcode.md)に従う。製品コード・project・tests は変更せず、既存差分を保持する。

| 固定項目 | 値 |
| --- | --- |
| 対象 | macOS 27.0+、Koecho scheme、Debug |
| Bundle ID | `com.ryotapoi.Koecho.Verification` |
| Info.plist の表示名・bundle 名 | `Koecho Verification` |
| 実行ファイル | `Koecho.app/Contents/MacOS/Koecho` |
| 署名 | Developer ID Application: Ryota Kurosaki (5AGP9L4RNN) |
| 証明書 SHA-1 | `85B7C4380400A535BE172DF27D367F6282068BE5` |
| 出力 | repository の `.tmp/verify-koecho/DerivedData/Build/Products/Debug/Koecho.app` |

Bundle ID は通常版の UserDefaults / TCC identity と分けるため、表示名は本人が対象を認識するため、固定証明書と path は再ビルド時の署名 requirement と権限継続性を保つために使う。固定 path は checkout ごとに異なるが、複数 worktree の検証版は同じ UserDefaults domain と履歴保存先を共有するため同時に操作しない。

上の証明書と private key が利用可能であることが前提。使えない場合は blocked とし、ad-hoc や別証明書へ自動で切り替えない。`PRODUCT_NAME` / `PRODUCT_MODULE_NAME` の一括 override は依存 SPM target の出力を衝突させるため使わない。

履歴は `~/Library/Application Support/com.ryotapoi.Koecho.Verification/history.json` に保存され、通常版の履歴を読み込まず、起動時整理・追加・削除も検証版の保存先だけに作用する。通常版の旧小文字パスからの移行は通常版だけが行う。同一 Bundle ID の検証版 worktree 同士では履歴を共有するため、同時に操作しない。`Enable History` off は検証中の記録を残したくない場合に選ぶ。通常版の履歴を保護するための必須条件ではなく、検証版自身の起動時整理は off でも実行される。通常版の履歴をバックアップ復元や削除で自動操作しない。

メニューバー名 `Koecho`、Settings タイトル等は製品コードに固定されている。全 UI が Verification 表示になるとは期待しない。AX の操作対象は所有する専用 PID、CUA の対象は専用版の絶対パスで識別する。通常版を終了・操作しない。クリップボード、マイク、global hotkey、貼り付け先は OS と共有する。

## Build-only

ビルドと署名だけ確認する場合は次を使う。起動はしない。

```sh
.agents/skills/verify-koecho/scripts/session.py prepare-build --run koecho-build-check
.agents/skills/verify-koecho/scripts/build_launch.py build --run koecho-build-check
.agents/skills/verify-koecho/scripts/session.py cleanup --run koecho-build-check
```

build-only run は launch / adopt を拒否する。実画面確認には別の未使用 run で通常の prepare が必要。`DEVELOPER_DIR` 未設定なら現在の xcode-select を使い、Beta の run だけ環境変数を設定する。build.log、build-result.json、identity.json は cleanup 後も残る。build-only は履歴・OS 権限に触れない。専用版の起動と実操作の証拠とは分ける。

## Launch

repository root から helper を実行する。`RUN` は毎回異なる一つのディレクトリ名にする。ここでは `20261002-script-check` を使う。launch の前に [操作を始める前の承認](#操作を始める前の承認) を得る。helper の process 読取・停止や保護された skill 配下への書込みで sandbox に拒否された場合は、その操作だけ escalation する。

```sh
.agents/skills/verify-koecho/scripts/session.py plan
.agents/skills/verify-koecho/scripts/session.py prepare --run 20261002-script-check
.agents/skills/verify-koecho/scripts/build_launch.py build --run 20261002-script-check
.agents/skills/verify-koecho/scripts/build_launch.py launch --run 20261002-script-check
```

`prepare` 成功後だけ次へ進む。既に専用アプリが起動中なら別 run として所有せず作業を止める。`owner.json` が別 run の場合も、その run の後片付けまで進めない。`plan` の設定を使う専用 helper でビルドし、固定 app を起動する。`build` のログと成否は run の証拠ディレクトリに保存する。`launch` は同じ run の成功記録と固定 app の署名を起動前に検査する。launch は `adopt` を自動実行し、所有 PID を保存する。続けて `doctor` で固定 path、PID、開始時刻、署名と実行ファイル hash を検査する。失敗後は再起動前に状態を確認して所有 run を cleanup する。

初回 script 用 launchArgs は `-voiceInputMode off`。通常のキーボード入力・Settings・script 実行を使い、内部 setter や test hook は使わない。音声開始だけを抑止する。検証中の履歴を残したくない場合は、実画面の Settings → General で `Enable History` を off にし、その状態を確認する。検証版自身の起動時整理はこの設定でも抑止しない。Accessibility 要求、hotkey、外部 script、ペーストも抑止しない。

成功後に:

```sh
.agents/skills/verify-koecho/scripts/session.py doctor --run 20261002-script-check
```

`adopt` は起動前不在・固定実行パス・起動時刻・一件の PID を検査し、署名確認より先にその PID を証拠へ記録する。署名確認が失敗しても `cleanup` で所有 process を終了できる。起動コマンドの成功だけで識別済みとしない。`doctor` は read-only で Info.plist、固定証明書、署名検証、designated requirement、所有 PID / 起動時刻を確認する。UI readiness は保証しない。操作前と意外な失敗後に使う。実画面で対象メニューまたはパネルが観測できて初めて操作可能と判断する。初期パネルは非表示。

## 画面操作

### 操作を始める前の承認

**画面操作の前に一度止まる。** run を prepare し、専用版を起動する前に `.agents/skills/verify-koecho/scripts/ui.py --run "$run" hotkeys` で通常版の起動状況と両版のホットキーを確認する。

- 「これから約 N 分画面を操作します」と知らせ、操作対象とキー送信・共有クリップボード・貼り付け先など使うものを示す。通常版が起動中ならその旨と競合の有無を伝える。競合が確認できた場合だけ、通常版の終了を利用者に依頼する。競合が判定できない場合は操作前に止まり、判定できなかった理由を報告する。
- 「利用者の操作に加え、裏で動くエージェントやアプリも干渉する可能性があり、OK 後も結果が常に正しく取れるとは限りません。その前提で進めます」と伝え、明示的な OK を待つ。ビルドと画面に触れない準備は先に済ませてよい。OK を得たら、伝えた対象と時間内では操作ごとの確認を挟まず進める。範囲や時間を追加する場合は、新しい操作の前に改めて承認を得る。
- 結果が期待と違う場合は、操作直前と直後の前面アプリ、専用 PID の AX 状態、試験値とのクリップボード照合など、対象の前提を確認する。干渉が疑われるときは前提を整えて再試行を一度までとする。干渉と製品の不具合を切り分けられない結果はその旨を記録する。

### 専用 PID の AX とキー入力

リポジトリのルートで、専用版を launch・doctor してから使う。ヘルパーは所有 PID、起動時刻、実行パス、コード署名を照合する。AX またはイベント送信が sandbox に制限される場合は対象コマンドを承認付きで実行する。

```sh
ui=.agents/skills/verify-koecho/scripts/ui.py
"$ui" --run "$run" state
"$ui" --run "$run" menu list
"$ui" --run "$run" menu settings
"$ui" --run "$run" menu panel
"$ui" --run "$run" key right-shift
"$ui" --run "$run" key text 'verification'
"$ui" --run "$run" body
"$ui" --run "$run" key escape
```

入力パネルを開くときは `menu panel` と `key right-shift` のどちらかを選ぶ。右 Shift は専用版が右 Shift のシングルタップで、通常版の設定と競合せず、専用版の窓が 0 件のときだけ送る。キーは専用 PID に送る。各操作の成否は新しい AX 状態または本文で確かめる。起動直後に常駐アイコンが列挙されない場合は、同じ専用 PID のまま時間をおいて一度状態を取り直す。メニューの `cancel` と `quit` も使える。

`key confirm` は ⌘Return を送る。ペーストを試す場合は、承認済みの使い捨ての貼り付け先を用意し、表示中のピンと前面アプリを確かめてから送る。元の共有クリップボードは次のようにメモリに退避し、検証コマンドの成功・失敗後に復元する。値には試験用テキストだけを渡す。復元可能なデータ形式の範囲で復元する。共有クリップボードを使う検証を同時に実行しない。

```sh
"$ui" --run "$run" clipboard --timeout 30 verification-seed --command /path/to/check-run
"$ui" --run "$run" clipboard-equals verification-seed
```

`clipboard-equals` は、例えば `check-run` の中でアプリ自身の復元を検査するために使う。元の共有クリップボードの内容は出力・保存しない。

### Computer Use への接続

Settings または入力パネルを開き、`state` で窓を観測してから、`plan` が返した専用版の絶対パスを `cua.getApp` に渡す。Bundle ID は同一 ID の別ビルドが登録されると曖昧になる。撮影は専用アプリに限定する。クリック後は `getAXState()` で状態を取得し直す。窓を閉じた直後の timeout は AX の窓の有無と照合して扱う。

macOS 27.2.1 では Dock 表示の有無にかかわらず、窓なしで `timeoutReached`、Settings ありで取得成功を観測した。Dock 非表示の専用版は入力パネルだけでも通知ダイアログだけでも取得できた。入力パネルを閉じて同じ PID が窓なしに戻ると再び timeout した。通常の専用ビルドでこの手順を使う。

### 対象操作に必要な権限

権限が必要なら本人に対象を **Koecho Verification / com.ryotapoi.Koecho.Verification / plan の app 絶対パス** と示す。システム設定 → プライバシーとセキュリティ → アクセシビリティで対象を確認する。追加が必要な場合は + のファイル選択で Cmd+Shift+G に絶対 app path を入力する。入力監視も hotkey の必要性を確認して対象を設定する。マイクは Voice を on にして開始した際の対象アプリの要求を本人が判断する。通常版の Koecho を選ばない。許可変更は新しいアクセスを与えるため、本人の判断で行ってもらう。CUA backend 自身の権限と Koecho の権限は別物。TCC DB 読取・reset はしない。

## 権限維持を検証対象にした場合だけ

署名・Bundle ID・起動経路の変更や、再ビルド後に再許可を求められる問題など、権限維持そのものを確認するときに行う。通常の機能確認では、その操作に必要だった許可だけを記録する。

対象操作の成功後、許可項目・本人操作・対象 path を記録し、cleanup（build は保持し所有 marker を解放）→新しい run の prepare→`build_launch.py build`→`build_launch.py launch`→doctor を行う。前後の証明書 SHA-1 と designated requirement、Bundle ID、path が同じことを確認する。これだけでは TCC 維持の証拠にならない。

利用できる画面操作手段で、対象の許可が必要な同じ操作を再実施し、再許可の有無を確認する。Microphone の権限維持が対象なら、音声機能で確認する。音声確認の launch では `build_launch.py launch --run <run> --voice-input-on` を使い、明示的な `-voiceInputMode on` を渡す。off / on は Settings が永続化し得るため、単に off 引数を外す方法では保存済み off を解除できない。結果表に Accessibility / Input Monitoring / Microphone ごとに「初回設定」「再起動後の実操作」「再許可の有無」を残す。未設定・未操作の項目は未確認とする。script の成功だけで権限維持を検証済みとしない。

## Helper を変更した場合

helper の回帰テストは repository root で `python3 -B -m unittest discover -s .agents/skills/verify-koecho/scripts -p 'test_*.py' -v` を実行する。

## Evidence と Cleanup

証拠は `.tmp/verification/verify-koecho/<run>/`。scratch の外であり gitignored。`session.json`、doctor 出力、`build.log`、`build-result.json`、stdout / stderr / PID 限定 OSLog、実施者、操作、観測結果、所要時間、失敗、権限設定、残存ギャップを保存する。CUA の対象 app screenshot を取得できた場合だけ保存し、本人確認は報告文と実施日時で残す。実行不能は draft / blocked と記し、build 成功を実画面検証済みとしない。

```sh
.agents/skills/verify-koecho/scripts/session.py cleanup --run 20261002-script-check
```

所有 PID が同じ実行パス・起動時刻のときだけ SIGTERM を送る。scratch の削除・所有 marker の解放は同じ run の marker がある場合だけ行う。5秒で停止しない場合、または固定実行パスに未所有の process が残る場合は失敗を `session.json` に記録する。未所有 process は kill しない。残留時は scratch も保持する。後続の実画面確認に再利用できるよう固定 build は保持する。最終終了時は同じ cleanup に `--remove-build` を付けて所有 scratch を削除する。証拠、専用 UserDefaults、TCC 許可、検証版履歴は保持する。証拠が残ることと、無関係な既存差分を変更していないことを確認する。

## 起動オプションと観測

`build_launch.py build --run <run> --timeout 600` は Apple CLI を使い、[共通 helper](../../../scripts/verify.py) の timeout・残留検査と run のログを保存する。通常 build / tests の gate は [検証の正本](../../../docs/verification.md) にあり、このスキル限定ではない。

```sh
.agents/skills/verify-koecho/scripts/build_launch.py launch --run 20261002-script-check --arg=-AppleLanguages --arg='(en)' --env KOECHO_VERIFICATION_RUN=20261002-script-check
.agents/skills/verify-koecho/scripts/build_launch.py logs --run 20261002-script-check --pattern 'Accessibility|Script|Hotkey' --limit 30
```

起動環境は `open --env` で対象 process にだけ渡し、`launchctl setenv` はしない。引数は `--arg` を繰り返す（先頭が `-` なら `--arg=...`）。stdout / stderr は evidence に直接保存し、OSLog は所有 PID と subsystem で限定する。`logs` は直近5分の保持済みログであり、無期限 stream や全イベントの保存を保証しない。debug が必要なら操作前に本人と対象・期限を決め、PID 限定 `log stream` を別の所有 process として管理する。機密値を引数や environment probe に使わない。
