# 59. 小型サメ料理と大型サメ挑戦までの育成短縮計画

- 作成日: 2026-07-19
- 状態: **実装・QA・独立レビュー完了**（2026-07-19）
- 起点: 子供プレイテストで「釣ったサメも食べたい」「低レベルのサメを食べて早くレベルを上げ、大型サメを狙いたい」という行動意図を確認
- 関連正本: `docs/30_v2_expansion_overview.md`、`docs/v2/E0_level_cap.md`、`docs/v2/E4_shark_danger_reef.md`、`docs/v2/E10_shark_raising.md`
- UI実装時の正本: `docs/19_ui_production_playbook.md`、`skills/tsuri-cooking-showcase-uplift/SKILL.md`、`docs/qa/cooking_qa.md`

## 0. 結論

小型サメ7種に専用料理「サメの竜田揚げ」を追加する。最初の1匹は従来どおり必ず生簀へ迎え、同種の2匹目以降だけをクーラーへ入れて料理に使えるようにする。

この追加の目的は、サメ飼育を置き換えることではない。Lv30で危険海域へ到達したプレイヤーに「小型サメを釣る → 食べてEXPを得る → Lv33のレア枠 → Lv38の大型2種へ挑む」という短い中間目標を作り、現在のLv30〜38の停滞感を和らげることである。大型サメの `Lv38` と好物餌魚の条件、Lv50と飼育コンプによるメガロドン条件は維持する。

2026-07-19に本書の全DoDを通過し、小型7種の重複捕獲だけを例外として旧契約を上書きした。初回個体、大型2種、白帝、メガロドンの扱いは従来どおりである。

## 1. プレイテストから読み取れる課題

子供たちの要望は、料理バリエーションだけを求めたものではない。現在の進行を次のように理解し、自分たちで近道を探した結果とみなす。

1. Lv30で危険海域と小型サメに到達する。
2. 大型サメ2種はLv38に加えて好物餌魚が必要で、すぐには抽選対象にならない。
3. 釣った小型サメは生簀へ直行するため、同じサメを再び釣る短期的な報酬が弱い。
4. 「釣った魚を料理してレベルを上げる」という既に学習済みのルールを、サメにも適用したい。

したがって解くべき問題は「サメ料理がない」だけでなく、**Lv30〜38に大型サメへ向かう見える育成導線がないこと**である。

## 2. 目標と非目標

### 2.1 目標

- 小型サメの重複捕獲に、子供がすぐ理解できる使い道を与える。
- 調理のEXP獲得、初回ボーナス、レベルアップ演出をそのまま活用する。
- Lv30〜38を明確に短縮するが、Lv38条件自体は変更しない。
- 最初の1匹を誤って食べて生簀コンプを逃す後悔を発生させない。
- 「飼う」と「食べる」を排他的な確認ダイアログにせず、操作を増やさない。
- 既存セーブを新しい保存keyなしで互換にする。

### 2.2 非目標

- シュモクザメ、ホオジロザメ、深海の白帝、メガロドンを料理対象にしない。
- サメを市場で売れるようにしない。
- サメをサメの餌や釣行用の餌魚にしない。
- Lv38、好物餌魚、Lv50、なつき度100など既存の解放条件を緩和しない。
- `EXP_REQUIREMENTS` や難易度別EXP倍率を先に変更しない。
- 調理5状態のfreeze済み構成を、この機能のために全面再設計しない。

## 3. プレイヤー体験の確定フロー

### 3.1 捕獲時

| 状態 | 捕獲後の扱い | 表示 |
|---|---|---|
| 対象小型サメの初回捕獲 | 生簀へ直行。クーラーには入れない | 「初めての〇〇！ 生簀に迎えた！」 |
| 対象小型サメの2匹目以降 | クーラーへ1匹追加。生簀の個体・なつき度は維持 | 「〇〇を調理用に持ち帰った！」 |
| 大型2種・白帝・メガロドン | 何匹目でも現行どおり生簀・記録側で処理 | 現行文言を維持 |

初回かどうかは新しいフラグを保存せず、`record_catch()` 実行前の `caught_counts[fish_id] == 0` で判定する。既存セーブですでに捕獲済みの対象小型サメは、更新後の次回捕獲から重複扱いとなる。

捕獲直後に「生簀／料理」を選ばせない。初回保護を自動化し、2匹目以降も一度クーラーへ置くことで、料理するか残すかを港で落ち着いて決められるようにする。

CatchFanfareの報酬欄は現行の最大4行を維持し、サメの行き先をfallbackではなく**常時表示する最終行**として1行予約する。初回は「初回記録　図鑑に登録」も予約し、残る2行へ記録更新 → 撃破報酬 → 好物発見 → 称号の優先順で入るものだけを表示する。重複時は行き先以外の3行を同順で使う。これにより称号や記録が同時に出ても「生簀に迎えた／調理用に持ち帰った」を消さない。

### 3.2 料理時

- Lv30で専用レシピ「サメの竜田揚げ」を解放する。
- 調理画面では、クーラーにいる対象小型サメだけを左の魚一覧に表示できる。
- 対象小型サメを選ぶと「サメの竜田揚げ」だけを調理可能にする。既存5レシピは同じ3×2グリッド内で調理不可と表示する。塩焼き・つみれ汁など `allow_all_fish` の既存料理へサメを混ぜない。
- 通常魚を選んだ場合は、現行の5レシピを一切変えない。
- 食後は既存の `MEAL_RESULT → EXP_GAIN → LEVEL_UP_OVERLAY（該当時）` を通る。
- Lv38到達時のレベルアップ演出またはEXP結果に、次目標「大型サメに挑戦できる！ 好物の餌魚を用意しよう」を表示する。既存のLv5ボス解放と競合しない汎用unlock calloutとして扱う。

### 3.3 対象7種

対象判定はID列挙をUIへ散らさず、魚カタログの `shark_cookable: true` を正本とする。

| id | 名前 | 出現Lv | 現行 `food_exp` | 対象理由 |
|---|---|---:|---:|---|
| `nekozame` | ネコザメ | 30 | 150 | Lv30の通常入門枠 |
| `inuzame` | イヌザメ | 30 | 145 | Lv30の通常入門枠 |
| `dochizame` | ドチザメ | 30 | 165 | Lv30の通常枠 |
| `hoshizame` | ホシザメ | 30 | 180 | Lv30の通常枠 |
| `eporetto` | エポレットシャーク | 33 | 210 | Lv33のレア中間目標 |
| `darumazame` | ダルマザメ | 33 | 230 | 小型のレア中間目標 |
| `fujikujira` | フジクジラ | 33 | 250 | 小型のレア中間目標 |

`shark_cookable` は `shark: true`、`boss: false`、`min_level <= 33` の現行7行だけに付ける。将来サメを追加しても、サイズやLvだけから自動的に料理可へしない。追加種ごとに企画判断してカタログへ明示する。

## 4. レシピと初期バランス

### 4.1 レシピ定義

| 項目 | 初期値 |
|---|---|
| `recipe_id` | `shark_tatsuta` |
| カタログ上の `name` | 竜田揚げ |
| 画面上の料理名 | `〇〇の竜田揚げ`（企画上の総称は「サメの竜田揚げ」） |
| レシピ分類 | `shark_only: true` |
| 解放Lv | 30 |
| 対象魚 | §3.3の7種だけ |
| `exp_multiplier` | **0.25**（初期案2.0から100seed監査で校正） |
| 食事効果 | `reel_power +0.12` |
| 表示文 | 「しっかり下ごしらえした、力のつく揚げ物。次はもっと大きなサメへ！」 |

料理EXPは既存式 `round(food_exp × exp_multiplier)`、難易度補正、魚種×レシピ単位の初回2倍をそのまま使う。追加の連食ボーナス、日次制限、逓減は設けない。子供が理解済みのルールだけで完結させる。

`reel_power +12%` は大型サメへ向かう料理らしさを出す初期値であり、EXP短縮量とは別に監査する。既存の魚フライ `+10%` を完全に無意味にしないよう、サメ専用・Lv30解放・重複捕獲限定という入手制約を対価にする。

### 4.2 normal難易度の1食EXP

| サメ | 通常時 | その魚種で初めて竜田揚げを食べた時 |
|---|---:|---:|
| ネコザメ | 38 | 76 |
| イヌザメ | 36 | 72 |
| ドチザメ | 41 | 82 |
| ホシザメ | 45 | 90 |
| エポレットシャーク | 53 | 106 |
| ダルマザメ | 58 | 116 |
| フジクジラ | 63 | 126 |

Lv30で食べられる4種の初回合計は320 EXP、Lv33で増える3種まで含めた7種の初回合計は662 EXP。初期案2.0はLv38中央値を33→8セッション（75.8%短縮）、Lv50中央値を22セッションまで縮めて受入条件を超えた。0.25ではLv38が33→23（30.3%短縮）、Lv50が70となり、固定policyの両Gateを満たす。重複捕獲、通常魚の料理、サメへの餌やりを組み合わせて進める設計を維持する。

### 4.3 ペーシング受入条件

新設する `shark_cooking_progression_audit` は、次の固定policyで「現行ルート」と「小型サメ料理ルート」を比較する。実装者が有利な釣果列や魚の使い道を手で選んではならない。

| 条件 | 固定値 |
|---|---|
| 初期状態 | normal、Lv30・EXP 0、危険海域解放済み、サメ未捕獲、`shark_bonds = {}`、inventory空 |
| cohort | seed `0..99` の100走 |
| 1セッション | 危険海域で餌魚なしの**成功捕獲8匹**→帰港→資源消費。ファイト敗北・横取り・移動時間は除外し、EXP供給差だけを測る |
| 出現引数 | `spot_id = danger_reef`、`rig_id = nomase`、`environment_id = sunny_calm`、`time_slot_id = daytime`、`extra_fish_weight_modifiers = {}`。ヌシ条件とサメ餌魚補正を入れない |
| 抽選 | 両ルートへ同じ一様乱数列を与える。ただし各catch時点の現在Lvで `encounter_weights()` を再計算し、その時点でeligibleな魚へ同じ乱数を写像する。結果魚IDの固定列は使わない |
| 初回サメ | 両ルートとも生簀へ迎え、EXP源にしない |
| 通常魚 | 両ルートとも、捕獲済みサメが0ならinventoryへ保持する。1種以上いれば、過去持越し→当セッション捕獲順で、好物判定になる相手を優先し、次になつき度が最も低い相手へ全て餌やりする。同点は `get_raiseable_shark_ids()` 順 |
| 重複小型サメ | 現行ルートではEXPなし。料理ルートでは帰港時に全て `shark_tatsuta` へ調理し、魚種ごとの初回2倍を適用 |
| EXP付与順 | 1セッション内は通常魚の餌やりを捕獲順、その後に料理可サメを捕獲順で調理。各付与後にlevelを更新する |
| 停止条件 | 最初にLv38へ到達したセッション数と、同じ走を継続してLv50へ到達したセッション数を別々に記録 |
| 集計 | 100走のmedianを主値、p25/p75とmin/maxを併記。短縮率は各seedの比率ではなく、両ルートのmedianセッション数から算出 |

この監査は戦闘勝率や実時間ではなく、**同じ成功捕獲数に対する進行資源の差**を隔離して測る。実プレイの所要時間は子供プレイテストで別に観測し、機械監査の乱数やpolicyを結果に合わせて変更しない。

- normalの固定policyで、Lv30→38のmedianセッション数を現行比 **20〜35%短縮**する。
- 15%未満なら体感差不足、40%超なら大型サメ到達を急ぎすぎとして `shark_tatsuta.exp_multiplier` を先に調整する。
- Lv30→50全体の料理ルートmedianはE0/E10の50〜70セッション想定へ収める。ズレた場合も `EXP_REQUIREMENTS` は最後の手段とする。
- easy / normal / hardのEXP倍率はE7の既存値をそのまま適用し、プレビューと実獲得値を全難易度で一致させる。
- Lv38到達後も大型2種は好物餌魚なしでは抽選テーブルへ入らないことを `shark_lure_audit` で再確認する。

## 5. データ・保存契約

### 5.1 魚カタログとpure関数

- `fish_expansion_data.gd`: 対象7種へ `"shark_cookable": true` を追加する。
- `game_data.gd`: `is_cookable_shark_id(fish_id) -> bool` と `get_cookable_shark_ids() -> Array[String]` を追加する。
- `get_all_inventory_fish_ids()`: 非サメに加えて料理可サメを返すよう改訂する。これにより重複捕獲は既存 `inventory` とクーラー数表示を利用する。
- `get_all_sellable_fish_ids()`: `get_all_inventory_fish_ids()` のaliasをやめ、サメを必ず除外する。
- `get_all_cookable_fish_ids()`: 非サメ＋料理可サメを返す。ただし `get_recipe()` の `allow_all_fish` 展開ではサメを除き、専用レシピの明示 `allowed_fish` だけが7種を許可する。
- `inventory_sellable_fish_total()` と `inventory_cookable_shark_total()` をpure集計として用意し、港の市場バッジと調理導線が在庫総数だけを見て誤案内しないようにする。

`cooking_screen.gd` の `_recipe_entries_for_fish()` は次の文脈表示にする。

- 通常魚選択時: `shark_only` recipeを一覧から除外し、現行の5レシピ＋「ヒラメのムニエル」previewの6枠を維持する。
- 料理可サメ選択時: `shark_tatsuta` を先頭かつ初期選択にし、既存5レシピを調理不可として残して6枠を維持する。
- 料理不可サメ: そもそも左魚一覧に入れない。

これによりrecipe追加で7枚目を作ったり、通常魚のpreview枠を消したり、3×2のfreeze済みグリッドを拡張したりしない。大絵・カード・結果には専用料理素材を使い、小さいrecipeアイコンだけは既存の揚げ物アイコンを再利用してatlas拡張を避ける。

UIや`PlayerProgress`が7IDを再列挙することは禁止する。判定の正はカタログと上記pure関数に置く。

### 5.2 捕獲とインベントリ

`PlayerProgress.record_catch()` の結果へ次を追加する。

```gdscript
{
  "sent_to_shark_pen": bool,
  "stored_for_cooking": bool,
  "first_catch": bool,
}
```

- 初回サメ: `sent_to_shark_pen = true`、`stored_for_cooking = false`。
- 料理可サメの重複: `sent_to_shark_pen = false`、`stored_for_cooking = true`、`inventory[fish_id] += 1`。
- 料理不可サメの重複: 現行どおりインベントリへ入れず、`sent_to_shark_pen = true` を維持する。

`caught_counts`、`spot_caught_counts`、`best_sizes`、称号、初回ボス報酬の処理順は変えない。サメ専用の別倉庫は作らない。

現行runtimeは在庫上限を強制していない一方、一部UIだけが`/20`を表示している。本機能で料理用サメ在庫が増えると`21 / 20`が容量超過に見えるため、Slice Cで分母表示を撤去し「クーラー n匹」または「n匹保管中」へ統一する。これは容量を20→無限へ変える仕様変更ではなく、**実装されていない上限を表示しないP1整合修正**である。19/20/21匹と一覧scrollを実スクショ確認し、容量制を将来導入する場合は別仕様として保存・満杯時処理から設計する。

`PlayerProgress.cook_and_eat()` の現行「全サメ拒否」は、`is_cookable_shark_id(fish_id) && recipe_id == "shark_tatsuta"` の組み合わせだけを許す明示guardへ置換する。`allowed_fish` も必ず通し、将来recipe追加時に料理可サメへ自動開放しない。`cooking_exp_preview()` と実獲得結果は同じ組み合わせで監査する。

### 5.3 保存互換

新しいsave keyは追加しない。料理用サメ在庫は既存の `inventory` に保存する。

- 旧save: `inventory` にサメがなくても正常。捕獲済み判定は `caught_counts` から継続する。
- 新save: `inventory` のうち、既知かつ `shark_cookable: true` のIDだけを正常なサメ在庫として保持する。
- 大型・boss・未知サメIDが `inventory` に注入されていた場合はロード正規化で除去し、売却・料理・餌・餌魚の全経路でも拒否する。
- `inventory` のJSON安全整数、総和上限、main/backup候補選択はdocs/30 §4-1の現行契約を維持する。
- 非空 `pending_buff` に `recipe_id = shark_tatsuta` が入った新saveを正常fixtureへ追加し、既存のrecipe/stat/value/text一致検証を通す。

### 5.4 他システムとの境界

| システム | 料理可サメの扱い |
|---|---|
| 市場 | 一覧に出さず、単体・一括売却とも拒否 |
| サメ飼育の餌 | 現行の `food.shark` guardで拒否 |
| 釣行用の餌魚 | 現行の `food.shark` guardで拒否 |
| 依頼 | 現行どおり `shark: true` を抽選・納品対象外 |
| クーラー/ステータス | 通常在庫として数と種類を表示 |
| 魚図鑑・称号 | `caught_counts` 正本のため変更なし |
| 生簀 | 初回個体となつき度を維持。料理で減らない |

港の導線は、納品可能依頼を最優先とする現行規則を維持したうえで次のように分ける。

1. 調理可能なサメ在庫が1匹以上ある: 調理場へ「サメの竜田揚げを作ろう」と誘導し、調理場へ通知バッジを付ける。
2. 売却可能な通常魚が1匹以上ある: 現行どおり魚市場へ誘導し、市場バッジを付ける。
3. サメ在庫しかない場合: 市場バッジと「魚市場で売ろう」は出さない。

フッターの「クーラーボックス n匹」は売却可否に関係なく全在庫を数える。

依頼は `bulk` / `rare` / `size` / `cuisine` の生成候補から全サメを除外する。旧saveへサメの納品・記録・料理依頼を注入したfixtureはロード修復で除去して3件へ補充し、直接納品を試みても失敗してサメ在庫を消費しないことを確認する。

## 6. UI・文言・素材計画

### 6.1 調理5状態

- `COOK_SELECT`: 所持中の対象サメ行、専用レシピカード、獲得EXP、巻力+12%、所持数を表示する。
- `MEAL_RESULT`: 「〇〇の竜田揚げを食べた！」、料理大絵、通常EXP、初回ボーナス、合計、次の釣行効果を表示する。
- `EXP_GAIN`: 現行ゲージ演出を再利用し、高EXPでも4桁表示・レベルまたぎ・Lv38到達が欠けないことを確認する。
- `LEVEL_UP_OVERLAY`: `level_from < 38 && level_to >= 38` のcrossingで大型サメcalloutを追加する。タイトルは「大型サメに挑戦可能！」、本文は「危険海域で好物の餌魚を使うと、シュモクザメ／ホオジロザメが現れる」とし、Lv38だけで無条件出現するような誤解を避ける。CTAは現行OKを使い、他画面のthumbnailを直接参照しない。
- `STATUS_SUMMARY`: 効果中の料理名が「エポレットシャークの竜田揚げ」でも収まり、巻力+12%が読めることを確認する。

既存freezeの座標・背景・カード枠・C1-A〜C3採用素材は動かさない。長い魚名と料理名がP1を起こす場合は、まず表示名短縮または既存ラベルの折返し契約で解き、構成再オープンはdocs/19の3条件に従う。

level milestoneは `level_unlock_callouts(level_from, level_to) -> Array[Dictionary]` のpure結果としてLv5とLv38を列挙する。同じEXP付与で両方を跨ぐsave fixtureでは、単一calloutへ「港の大物」と「大型サメ」の2行をLv順に併記し、どちらも捨てない。通常プレイのLv37→38、複数level跨ぎ、Lv38開始、Lv50到達をcontent/layout/input smokeへ固定する。

### 6.2 新規素材slot

新しい有機一点物は料理大絵1点だけに限定する。

- source候補: `tools/source_assets/cooking/shark_tatsuta_source.png`
- 製品素材: `assets/showcase/cooking/dish_feature_shark_tatsuta.png`
- 内容: 大皿の竜田揚げ、湯気、レモンまたは港町らしい添え物。サメ本体の残酷な表現、血、歯、頭部は描かない。
- 日本語・数値・ロゴは焼き込まない。
- 生成・採用時は同じコミットでprocessor、`docs/31_asset_ledger.md`、`tools/cooking_content_audit.*`、QA比較証拠を更新する。
- `reference/cooking_flow/01〜05` は状態構成の参照に使い、直接ゲームへimportしない。

魚行のサメ画像は新規コピーを作らず、現行どおり `FightFishAssets` 経由で `assets/showcase/fish/` の共有portraitを使う。

### 6.3 世界観上の表現

- 「港の料理人がしっかり下ごしらえした料理」として明るく表現する。
- 生簀の最初の1匹を守ることで、飼育中の個体を食べたように見せない。
- 実在種の保護状況や食用可否を一律に断定する説明は置かない。ゲーム内で港が扱える7種だけというルールに留める。
- 子供向けの表示では、料理の魅力と次の目標を中心にし、現実の調理方法を手順化しない。

## 7. 実装スライス

各スライスは1 concern・別commitとし、`player_progress.gd` のownerを重ねない。A→B→C→D→Eの順で統合する。

### Slice A — カタログ・pure判定・数値監査

- 触る: `src/autoload/fish_expansion_data.gd`、`src/autoload/game_catalog_data.gd`、`src/autoload/game_data.gd`、新設 `tools/shark_cooking_progression_audit.gd/.tscn`
- 触らない: `player_progress.gd`、UI、素材、`EXP_REQUIREMENTS`、大型サメ抽選値
- DoD: 対象7種/除外4枠、専用recipe、通常recipeへの混入なし、`level_unlock_callouts()` のLv5/Lv38 crossing、§4.3の100seedペーシング表、3難易度のEXP値が監査出力される

### Slice B — 捕獲・在庫・保存互換

- 触る: `src/autoload/player_progress.gd`、`src/ui/components/catch_fanfare.gd`、`tools/shark_pen_smoke.gd/.tscn`、`tools/save_system_smoke.gd`、必要な捕獲smoke
- 触らない: 調理UI、料理素材、生簀freeze、餌魚抽選
- DoD: 初回は生簀、2匹目はクーラー、既存捕獲済みsaveの次回はクーラー、大型/未知サメは在庫に残らない、市場・餌・餌魚・依頼へ流れない、save main/backup回帰がgreen。捕獲ファンファーレは初回/重複×記録更新×称号獲得を検証する

### Slice C — 在庫consumerの表示・導線

- 触る: `src/ui/harbor_screen.gd`、必要な `market_screen.gd` / `status_screen.gd` / 調理status componentの表示境界、`tools/harbor_screen_smoke.gd/.tscn`、市場smoke、`tools/status_smoke.gd`
- 触らない: 調理5状態、料理素材、港のfreeze矩形、司令盤素材
- DoD: 通常魚だけ／サメだけ／両方／在庫なしの4状態で、フッター総数、市場バッジ、調理バッジ、次のおすすめが§5.4どおりになる。サメだけで空の市場へ誘導せず、19/20/21匹で偽の`/20`表示がなく、一覧scrollと最長名が欠けない

### Slice D — 調理フロー・Lv38導線・素材

- 触る: `src/ui/cooking_screen.gd`、`src/ui/components/level_up_panel.gd`、調理所有component、`tools/cooking_preview.gd`、`tools/cooking_flow_smoke.gd`、`tools/cooking_content_audit.gd`、`tools/cooking_layout_audit.gd`、`assets/showcase/cooking/` の新規1slot、対応processor/source、`docs/31_asset_ledger.md`、`docs/qa/cooking_qa.md` と evidence
- 触らない: C1-A〜C3の採用済み素材、他画面素材、`palette.gd` の既存値、調理freeze値
- DoD: 7種すべてで選択→調理→消費→EXP→Lv38 crossing calloutが成立し、Lv5+Lv38同時跨ぎ、長名・初回済み・EXP上限・効果上書き状態でもP1がない

### Slice E — 統合監査と独立レビュー

- read-only review: 仕様逸脱、サメの売却/餌化、初回個体消失、EXP過多、長文P1、save互換を重点確認
- レビュー担当へ結論を先に伝えず、P0/P1/P2/P3と根拠行、再現コマンドを返させる
- 親がdiff、監査表、実スクショ、同一状態の参照比較を確認してから進捗をdocs/30へ反映する

## 8. 最終DoD

機能完了には次をすべて満たす。

1. 初回の対象小型サメは必ず生簀へ入り、料理在庫にならない。
2. 同種2匹目以降だけがクーラーへ入り、「サメの竜田揚げ」に1匹消費される。
3. 7種以外のサメは市場・料理・飼育餌・釣行餌魚・依頼のどこにも流れない。依頼生成、旧save修復、直接納品拒否でサメ在庫を消費しない。
4. 通常魚の既存5レシピとpreview6枠、サメ飼育、餌魚耐久、大型サメ抽選、メガロドン条件が回帰する。
5. normalのLv30→38推定短縮が20〜35%に収まり、Lv30→50の50〜70セッション想定を大きく壊さない。
6. 3難易度で料理EXPプレビューと実獲得が一致する。
7. 既存save、捕獲済みサメを含むsave、不正な大型サメ在庫を含むfixtureが契約どおりにロード/補正される。
8. 1280×720の5状態で長い魚名、4桁EXP、Lv38到達、Lv5+Lv38同時跨ぎ、初回済み、効果上書きを実スクショ確認し、`docs/qa/cooking_qa.md` に判断を記録する。
9. 新素材の作者・ライセンス・入手元を `docs/31_asset_ledger.md` に同commitで記録する。
10. 次の検証がすべてgreen:

```bash
./tools/cooking_visual_qa.sh
./tools/cooking_verify.sh
./tools/save_system_verify.sh
# shark_cooking_progression_audit / shark_pen_smoke / shark_lure_audit / difficulty_fight_audit
# はプロジェクトのGodot scene runnerで個別実行
./tools/validate_project.sh
git diff --check
```

## 9. 実装後に更新する正本

DoD達成後の統合commitで次を更新した。

- `docs/30_v2_expansion_overview.md`: 計画中→完了、E10備考、決定#21の実装日
- `docs/v2/E4_shark_danger_reef.md`: 小型7種の重複捕獲例外
- `docs/v2/E10_shark_raising.md`: 生簀直行契約、料理除外、経験値ペーシング
- `docs/05_データ仕様.md`: `shark_cookable` とinventory境界（必要な場合）
- `docs/09_パラメータ調整表.md`: `shark_tatsuta` の採用倍率（数値確定後）
- `docs/31_asset_ledger.md`: 新規料理素材
- `docs/qa/cooking_qa.md`: 5状態の採否・freeze・証拠

## 10. 実装結果（2026-07-19）

- 100seed固定監査: normalのLv30→38中央値は現行33セッション、料理ルート23セッションで **30.3%短縮**。Lv30→50は70セッションで受入範囲内。
- 捕獲・保存: 小型7種は初回を生簀へ保護し、同種2匹目以降だけを既存inventoryへ保存。旧save、正常な料理buff、不正な大型・boss・未知サメ在庫の正規化を回帰確認した。
- 境界: 料理用サメは市場・一括売却・飼育餌・釣行餌魚・依頼から除外。大型サメのLv38＋好物餌魚、メガロドンのLv50＋飼育コンプ条件は不変。
- UI: 通常魚の既存5料理＋previewを維持し、サメ選択時は専用料理1＋既存料理5 unavailableの3×2固定。長い正式料理名、4桁EXP、Lv38 callout、19/20/21匹表示を1280×720のruntime 5状態で確認した。
- 素材: `dish_feature_shark_tatsuta.png` とsource/processorを追加し、素材台帳・ライセンス・content audit・決定性監査を通過した。
- 最終検証: `cooking_visual_qa.sh`、`cooking_verify.sh`、`save_system_verify.sh`、focused shark/harbor/market/status/quest監査、`validate_project.sh`、`git diff --check` がgreen。実装スライスの独立再レビューは **P0/P1/P2 = 0**。
