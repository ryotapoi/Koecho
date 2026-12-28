# Koecho

常に [開発時の規則](docs/development.md) を読み、作業全体に適用する。

## 作業ごとの入口

- プロジェクトの原則（要件に答えがなく、どうするか判断するとき）: [docs/principles/](docs/principles/)
- 非目標・守る制約: [要件](docs/requirements.md)
- 設計・責務・依存方向を変える: コード・テストと [機械で強制している規則](docs/enforced-rules.md)。検査に置き換えられていない判断は [decisions/](decisions/)（読むだけにし、新しい ADR は作らない）
- 外部スクリプトを作る・入出力を変える: [スクリプトの契約](docs/script-interface.md)
- 変更を検証する・利用者に操作の手順を渡す: [必須 gate](docs/verification.md)
- 繰り返したミスを防ぐ規則を確かめる・足す: [機械で強制している規則](docs/enforced-rules.md)
- 入力パネルの確定・取消・貼り付けなどの受付や順序、または本文編集中のキー入力・カーソル移動と音声結果・認識器再生成の関係を変える: [verify-formal-input-panel](.agents/skills/verify-formal-input-panel/SKILL.md)
- Xcode・build・test を操作する: [Xcode 操作](docs/xcode.md)
- 専用検証アプリの窓を開いて撮影する: [verify-koecho](.agents/skills/verify-koecho/SKILL.md)
- 文書・ADR・backlog の配置や内容を変える: `/poi:principle information-management`
- AppKit・Swift・Speech の既知の罠を調べる: [プラットフォーム観測](docs/platform-observations.md)
- 音声認識の語彙・発音モデルを再検討する: [実験記録](docs/speech-custom-vocabulary-experiments.md)
- 今後の作業・版に含める作業を確認する: [backlog](backlog/backlog.md)
- 困っていること・思いつき・決まっていないことを確認する・書く: [inbox](backlog/inbox.md)
- 版を切る: [リリース手順](docs/release.md)

過去の判断理由が必要な場合だけ、git 履歴を参照する。
