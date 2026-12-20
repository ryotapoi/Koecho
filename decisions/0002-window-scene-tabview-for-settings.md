---
status: current
---

# ADR 0002: Window scene + NavigationSplitView for settings UI

## Decision

設定は単一の `Window` scene にまとめ、`NavigationSplitView` でサイドバーと詳細を表示する。カテゴリをいつでも選べるように、サイドバーを固定幅にしてトグルを隠す。Scripts などページ独自の一覧と詳細がある場合は、詳細領域の内側で `HStack` と `Divider` を使う。

Koecho にはメインメニューバーがなく、Cmd+, は使えない。このショートカットはメニューに表示しない。
