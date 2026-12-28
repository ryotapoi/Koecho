---
name: verify-koecho
description: Koecho 専用検証アプリのウィンドウを開いて観測・撮影する、または専用ビルドの起動環境を調べるときに使う。署名、所有する PID の識別、証拠保存、後片付けを扱う。
---

# Koecho 専用検証アプリの撮影

実画面の確認の扱いは [検証の正本](../../../docs/verification.md#実画面と-os-連携) を参照する。

## 正本と隔離の限界

作業開始時にリポジトリの AGENTS.md を読む。Xcode は [Xcode 操作](../../../docs/xcode.md) に従う。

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

専用版の起動時に整理する履歴は `~/Library/Application Support/com.ryotapoi.Koecho.Verification/history.json` にある。メニューバーの表示名は通常版と同じ Koecho なので、AX は所有する専用 PID、CUA は専用版の絶対パスで対象を識別する。通常版を終了・操作しない。

## Build-only

ビルドと署名だけ確認する場合は次を使う。起動はしない。

```sh
.agents/skills/verify-koecho/scripts/session.py prepare-build --run koecho-build-check
.agents/skills/verify-koecho/scripts/build_launch.py build --run koecho-build-check
.agents/skills/verify-koecho/scripts/session.py cleanup --run koecho-build-check
```

build-only run は launch / adopt を拒否する。実画面確認には別の未使用 run で通常の prepare が必要。`DEVELOPER_DIR` 未設定なら現在の xcode-select を使い、Beta の run だけ環境変数を設定する。build.log、build-result.json、identity.json は cleanup 後も残る。build-only は履歴・OS 権限に触れない。専用版の起動と実操作の証拠とは分ける。

## Launch

リポジトリのルートで未使用の run 名を指定する。既に別の run が専用版を所有している場合は、その run の操作や片付けを行わない。

```sh
.agents/skills/verify-koecho/scripts/session.py plan
.agents/skills/verify-koecho/scripts/session.py prepare --run 20261002-screen-capture
.agents/skills/verify-koecho/scripts/build_launch.py build --run 20261002-screen-capture
.agents/skills/verify-koecho/scripts/build_launch.py launch --run 20261002-screen-capture
```

`prepare` と `build` の成功を確かめてから進む。`launch` は専用版を署名で照合して起動し、PID を所有記録へ保存する。既定の起動引数は `-voiceInputMode off`。続けて `doctor` で実行パス、PID、開始時刻、署名と実行ファイルのハッシュを照合する。

```sh
.agents/skills/verify-koecho/scripts/session.py doctor --run 20261002-screen-capture
```

### 設定を変えて確かめる

検証版の設定は、設定画面を操作せず、検証版が止まっている間に `defaults` で書き換える。設定は次の run にも残るため、確認の前提になる項目は毎回書く。通常版の `com.ryotapoi.Koecho` には書かない。

```sh
domain=com.ryotapoi.Koecho.Verification
defaults write "$domain" pasteDelay -float 2
defaults write "$domain" hotkeyConfig -data "$(printf %s '{"modifierKey":"option","side":"right","tapMode":"singleToggle"}' | xxd -p | tr -d '\n')"
```

キー名は `SettingsKey` にある。ホットキーやショートカットなど、JSON を `Data` で保存する項目は `-data` で書く。

音声入力（`voiceInputMode`）は起動引数が優先され、`defaults` で書いた値は使われない。オンにするときは `build_launch.py launch` に `--voice-input-on` を付ける。

### 利用者と同じ Mac で確かめる

- 利用者に操作してもらう確認では、設定と起動を済ませてから頼み、終わったと言われるまで、委譲先も含めて画面を操作しない。
- agent が computer use でマウスやキーボードを動かす必要があるときは、始める前に利用者へ知らせる。

## 窓を開いて撮影する

専用版の観測・窓を開く操作・撮影には事前承認を求めない。ヘルパーは署名と所有記録を照合した専用 PID に AX を限定する。AX が sandbox に制限される場合は対象コマンドだけを承認付きで実行する。

```sh
ui=.agents/skills/verify-koecho/scripts/ui.py
run=20261002-screen-capture
"$ui" --run "$run" menu list
"$ui" --run "$run" menu settings   # または menu panel
"$ui" --run "$run" state
```

窓を観測してから `plan` の専用版の絶対パスを `cua.getApp` に渡し、そのアプリの窓を撮影する。Bundle ID が同じ別ビルドは対象解決を曖昧にする。窓がないと取得がタイムアウトし、Settings や入力パネルを開くと取得できる。通常の Dock 非表示の専用版を使う。

確定するとパネルが閉じる。ほかに専用版の窓がなければ、直後の `cua.getApp` は `timeoutReached` になる。これだけで確定や貼り付けの失敗とは判断せず、確定も押し直さない。貼り付けの結果は、貼り付け先に保存した本文と、確定前後のクリップボードの比較で確かめる。専用版の観測を続けるときは、`menu settings` か `menu panel` で窓を開いてから取得し直す。

## Evidence と Cleanup

証拠は `.tmp/verification/verify-koecho/<run>/` に残す。build・PID の照合と、窓・スクリーンショットの観測結果を分けて記録する。

```sh
.agents/skills/verify-koecho/scripts/session.py cleanup --run 20261002-screen-capture
```

所有 PID が同じ実行パス・起動時刻のときだけ停止する。最終終了時は `--remove-build` を付け、同じ run の scratch を片付ける。未所有の process が残る場合は停止せず、cleanup の失敗を記録する。専用版に限定した直近の OSLog が必要な場合は `build_launch.py logs --run <run>` を使う。

### 中断からの回復

`prepare` または `prepare-build` の中断後は、同じ run に `cleanup` を実行する。所有記録がその run を指し、固定パスにプロセスがなければ、`session.json` が欠けていても所有を解放できる。

`launch` が中断した場合、同じ run の `session.json` に `launch.requested_at` が記録され、`owned` が空で、固定実行パスに起動要求以降のプロセスが一つだけあると確認できたときは、元の run に `adopt` を実行してから `cleanup` を実行する。開始時刻は `ps` の秒精度で照合する。

```sh
.agents/skills/verify-koecho/scripts/session.py adopt --run 20261002-screen-capture
.agents/skills/verify-koecho/scripts/session.py cleanup --run 20261002-screen-capture
```

所有 PID が記録済みか、固定パスにプロセスがない場合は、同じ run の `cleanup` から始める。所有の解放を確認した後、別の未使用 run で `prepare` または `prepare-build` を実行する。
