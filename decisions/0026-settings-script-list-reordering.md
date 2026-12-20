---
status: current
---

# ADR 0026: Settings の Scripts 一覧は `.onMove` を維持する

## 判断

Settings の Scripts 一覧は `.onMove` を維持し、行の選択と編集対象、既存の保存・保護経路を保つ。

入力パネルの script strip では `.reorderable()` と `.reorderContainer` を使う。

## 理由

macOS 27.0 と Xcode 27.0 の隔離画面では、`reorderContainer` を付けた List の選択がクリックで更新されなかった。新 API 版は並べ替え先の変換、既存 helper の呼び出し、設定 setter への代入が必要で、旧方式の `settings.moveScripts(from:to:)` への接続より処理が増える。選択を迂回処理で補う前提で採用する理由はない。
