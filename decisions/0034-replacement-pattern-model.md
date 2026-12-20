---
status: current
---

# 一つの置換ルールに複数の plain text pattern を持たせる

## 判断

plain text の一つの置換ルールは、複数の pattern を一回の照合で適用する。同じルールによる置換結果は再照合しない。

編集 UI の pattern 行は `ReplacementRulePattern` の一時的な ID で識別する。

## 理由

順番に pattern を適用すると先の置換結果が後の pattern に再一致するため、同じルール内では一回の照合にまとめる。

UI 行を配列 index で識別すると、途中行の削除で別行の focus や編集状態へ identity が移り得る。文字列自体を ID にすると編集中に変わり、重複入力も識別できない。永続化は文字列だけにして UI identity を分ければ、保存形式を行管理に引きずられない。

## 採らなかった案

- pattern ごとに順次置換する: 同じルール内で置換結果が次の pattern に干渉する。
- UI 行を index または pattern 文字列で識別する: 行の挿入・削除・編集と identity が連動する。
