---
status: current
---

# ADR 0015: Persist audio input device name in Settings

## Decision

マイクの選択欄で接続中のデバイスを選んだときは、保存したマイク名を更新する。「System Default」を選んだときは名前を消去する。未接続のデバイスが選択されたままなら、保存した名前を維持する。

デバイスが未接続の間は、マイクの選択欄に保存した名前を「(not connected)」付きで表示する。OS で名前を変更した場合は、利用者がデバイスを選び直すまで以前の名前が残ることを許容する。
