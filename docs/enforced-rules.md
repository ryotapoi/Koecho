# 機械で強制している規則

繰り返したミスから作った規則と、それを強制しているものの対応表。規則を足したら、この表にも足す。ミスが起こりえなくなった規則は消す。

| 規則 | 強制しているもの |
| --- | --- |
| UI 文字列を変える変更は、Xcode が書き出す `Koecho/Localizable.xcstrings` の更新を同じ commit に含め、日本語訳を揃え、stale のキーを残さない。訳さない文字列は `shouldTranslate: false` にする。 | `scripts/verify.py build` と `scripts/verify.py strings`（[Xcode 操作](xcode.md) の通常 build に含む） |
| 実画面ヘルパーは、所有を照合した専用 PID に AX とキー操作を限定する。右 Shift は通常版との設定の競合を検査してから送る。 | [verify-koecho の UI ヘルパー](../.agents/skills/verify-koecho/scripts/ui.py) と [macOS 操作](../.agents/skills/verify-koecho/scripts/ui.swift) |
