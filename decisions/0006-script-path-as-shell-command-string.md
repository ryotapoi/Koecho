---
status: current
---

# ADR 0006: Script path as shell command string

## Decision

`scriptPath` に渡すのは利用者が設定した値に限る。信頼できない入力を渡すとシェルインジェクションにつながる。

ファイル選択では、空白を含むパスを扱えるように、選んだパスを一重引用符で囲む。
