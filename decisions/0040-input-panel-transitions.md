---
status: current
---

# 入力パネルの状態と遷移を形式モデルに合わせる

## 判断

パネルの一回分の処理と、本文編集中の音声認識を [入力パネルのモデル](../specs/input-panel/InputPanel.tla) と [編集中の音声モデル](../specs/input-panel/VoiceLocalFinalization.tla) の状態に対応する Swift の型で表す。閉じた状態、編集中、音声停止待ち、手動・自動スクリプトの実行、貼り付け中を型で区別し、確定試行の宛先や加工前の本文などは必要な段階にだけ持たせる。ありえない状態の組合せをコンパイラで拒否できる形を優先する。モデル上で独立して進む処理は、Swift でも独立して進められるようにする。

モデルの各動作を、対応する Swift の遷移一つに結びつける。遷移を一か所から読めるようにし、実際の操作と非同期応答はそこで受付を決める。AppKit、認識器、スクリプト、貼り付けの作用は既存の境界で実行し、その結果を該当する回・試行の応答として渡す。確定本文は [`AppState`](../Packages/KoechoKit/Sources/KoechoPlatform/AppState.swift) が持ち、marked text と音声の未確定本文を含む編集バッファは [`VoiceInputTextView`](../Koecho/VoiceInputTextView.swift) が持つ。

入力パネルの操作は `InputPanelController` がつなぐ。`PanelLifecycleManager` は選択テキストの取得とウィンドウの開閉、`ReplacementService` は置換、`ScriptExecutionService` はスクリプト実行、`VoiceInputCoordinator` は認識器の操作と挿入位置を担う。これらは Main Actor で動作し、テキストビューへの操作は共通の `TextViewOperating` を通す。

## 検証

アプリのテストは観測できる振る舞いに絞り、型で保証できない作用の順序や本文の反映を、代表的な操作列と問題が出た割り込み順で確かめる。照合でモデルと Swift のずれが繰り返し見つかった時点で、TLC が探索した操作列を自動で再生する仕組みを再検討する。

## 理由

パネルの進行を複数の担当がそれぞれのフラグで判定すると、一つの操作がどの段階で受理されるかを確かめるために、各担当の判断と非同期処理の順序を組み直す必要があった。段階と必要な値を型でまとめ、各動作が状態を進める場所をそろえると、モデルと Swift を同じ単位で見比べられる。
