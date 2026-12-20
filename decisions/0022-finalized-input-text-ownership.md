---
status: current
---

# ADR 0022: 確定入力テキストの所有権と書き込み経路

## 判断

確定テキストの正本は `AppState.inputText` とする。`inputText` は `private(set)` とし、書き込みは `setInputText(_:)` だけを通す。`VoiceInputTextView` は AppKit が要求する marked text と、SpeechAnalyzer の volatile text を含む表示・編集バッファとして扱う。

`VoiceInputTextView` は、確定挿入、volatile 挿入、隣接する句読点の重複除去、typing attributes、callback suppression を所有する。`TextViewOperating` は storage と suppression state を公開しない。View で確定した内容は callback または明示的な同期点から AppState の mutation API へ反映する。

## 理由

View がまだ生成されていない panel lifecycle、panel 非表示時、script 実行中にも確定テキストを保持する必要がある。AppState はすでにアプリ状態の所有者であり、現在存在する状態を別型へ移しても追加の意味境界が生まれない。

`AppState` と `VoiceInputTextView` は役割の異なる 2 状態を持つため、View をプログラム更新する箇所では AppState 更新との同期が引き続き必要になる。
