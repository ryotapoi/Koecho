---
status: current
---

# 音声認識に SpeechAnalyzer を採用し、SDK 更新と並行性の変更を分ける

## 判断

製品の音声認識は `SpeechAnalyzerEngine` に一本化し、Speech framework の `SpeechAnalyzer` と、自動句読点を持つ `DictationTranscriber` を使う。

Xcode / SDK の更新と、Swift の言語モード、Package tools version、並行性の契約の変更は別の判断として扱う。

## 理由

macOS 標準 Dictation の `startDictation:` は開始成功を確認できず、起動タイミングや marked text による制御の限界があった。SpeechAnalyzer ならオンデバイスで認識開始・終了と volatile 結果をアプリで扱える。`DictationTranscriber` は口述向けの句読点を付けられる。macOS 27 を下限にすることで旧 OS 専用の可用性分岐は不要になる。

## 採らなかった案

- 標準 Dictation と SpeechAnalyzer の選択を残す: 利用者に認識実装の選択と Dictation 専用の起動制御を負わせる。
- `SFSpeechRecognizer` を音声入力の本線にする: 現行の口述向け結果・制御に対する選択理由がない。

## 境界

`VoiceInputEngine` をエンジンと controller の境界とする。入力欄と音声エンジンはそれぞれの実装が所有し、入力デバイス、モデル、locale、音声 callback はエンジン側で扱う。音声の有効・無効、再生成と反復発話の保持は [ADR 0039](0039-discard-results-from-captured-recognizer.md) が定める。
