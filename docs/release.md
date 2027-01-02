# リリース

版を切る・GitHub Release を公開する共通の手順は `release` skill に従う。本書はこのプロジェクト固有の事項だけを定める。版を切ること（タグ付けと push）と GitHub Release の公開は別の作業であり、公開は本人が出すと決めた版でだけ行う。

## 準備コミット

リリース直前に明示的な指示を受けて行う。

- `CHANGELOG.md` と `CHANGELOG.ja.md` の両方に、最終的なユーザー影響を記す。
- README の動作環境・使い方・画像を現在の挙動と照合し、必要な箇所を更新する。
- Xcode project のバージョンと build number を更新する。
- 不要になった backlog の分割ファイル・案内とその参照も整理する。
- 両 CHANGELOG・README の更新と、対象版の backlog グループの削除を同じコミットに揃える。
- 前の版のタグを引数に `scripts/human-review.sh` を実行し、一覧を利用者と確かめる（手順は `release` skill の「利用者と変化を確かめる」）。
- [必須 gate](verification.md) を実行してコミットする。

## タグ

準備コミットを push し、その commit の CI がすべて成功したら、`v<version>` タグを付けて push する。署名・公証と GitHub Release は待たない。

## GitHub Release

本人が公開も頼んだ版だけで行う。版を切る依頼だけなら、公証のスクリプトも実行しない。公開も頼まれたら、タグを push した後に次を行う。

- その版のタグを引数に `scripts/notarize-release.sh v<version>` を実行する。タグの commit からのビルド、署名、Apple の公証、公証済みアプリの取り出しと検査を行い、最後に zip の場所を表示する。Apple への送信には、Xcode の Settings > Accounts でサインイン済みの本人のアカウントが使われる。
- リリースノートは両 CHANGELOG の対象版を基に用意し、上でできた zip を添付する。前回の公開から今回までに Release を出していない版があれば、その CHANGELOG も含める。
