---
status: current
---

# ADR 0014: Separate OutputVolumeDucker class for volume ducking

## Decision

出力音量を一時的に下げる CoreAudio ヘルパーは `OutputVolumeDucker` に置き、出力デバイスに限定する。ヘルパーを分けることで、出力音量の制御と入力デバイスの管理を独立して変更できる。
