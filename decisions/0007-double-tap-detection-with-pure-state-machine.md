---
status: current
---

# ADR 0007: Double-tap detection with pure state machine and external timer

## Decision

`ModifierTapDetector` は純粋な状態機械とし、ダブルタップのタイマーは `HotkeyService` が管理する。AppKit のイベントとタイマーのスケジュール管理は検出器の外に置く。

ダブルタップの間隔は検出器で 300 ms とし、利用者向けの設定項目には含めない。
