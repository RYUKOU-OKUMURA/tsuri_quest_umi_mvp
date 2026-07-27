# E11-EXTERIOR / U-04 製品外装アセットブリーフ

Date: 2026-07-27

このブリーフは、タイトル画面の固定レイアウトを変えずに、正式製品iconとGodot boot splashを差し替えるための発注仕様である。`docs/19_ui_production_playbook.md` §3.2/§3.3および `docs/qa/title_qa.md` のfreezeを正とし、外装一点物の生成前に仕様を固定する。

## 共通判断基準

- 用途: 海釣りRPG「釣りクエスト ～海釣り編～」v1.0.0の製品外装
- 生成手段: built-in `image_gen`。新規生成、テキストプロンプトのみ。第三者画像・`reference/`画素・既存icon画素を入力しない
- 書き込み禁止: 日本語/英字、ロゴ文字、製品名、version、watermark、署名、UI枠内の説明文
- 色調: 濃紺、青緑、控えめな金。親しみやすいが玩具的すぎない、プレミアムな日本製釣りRPG
- 統一処理: 生成sourceを `tools/process_title_exterior_assets.py` で決定的に正規化し、product PNGだけをGodotへ配線する。sourceはprocessor以外から読まない
- 採用条件: 現行外装に対し、同一状態の1280×720原寸・縮小比較で第三者が明確な改善を判別できること。生成した事実や見栄えの好みだけでは採用しない

## 製品icon

- 出力: `assets/product/tsuri_quest_product_icon.png`
- source: `tools/source_assets/title_exterior/tsuri_quest_product_icon_source.png`
- product寸法: 1024×1024 RGB PNG（opaque）。四隅まで濃紺の不透明背景を保つ。生成sourceは1254×1254 RGBで、processorのcover縮小率は0.8166倍（1024/1254）。
- 用途: Godot `config/icon`。macOS/desktopの小サイズで魚＋釣り針/波の主シルエットが読めること
- 構図: 正方形の濃紺〜青緑の海面/深海背景。中央に右向きの銀灰色の魚、釣り針と一筋の波を金のアクセントで配置。主役は魚の輪郭、針、波の3要素に限定
- 質感: 手描き寄りの高密度な鱗とヒレ、細い金属感、柔らかな水中リムライト。小サイズでも輪郭が潰れない太さ
- Avoid: 文字、ロゴ、英字、日本語、watermark、枠内UI、魚群、人物、餌、ボート、写真切り抜き、汎用絵文字、過剰なネオン、玩具プラスチック、細すぎる釣り針、切れた魚体

## boot splash

- 出力: `assets/product/tsuri_quest_product_splash.png`
- source: `tools/source_assets/title_exterior/tsuri_quest_product_splash_source.png`
- product寸法: 1920×1080 RGB PNG（opaque）。runtime titleへ自然につながる横長海景。生成sourceは1672×941 RGBで、processorのcover拡大率は約1.1483倍（1920/1672、実寸1920×1080へ正規化）。
- 用途: Godot boot splash。中央の安全域にruntime titleが現れるため、中央〜左中央へ強いディテールを置かず、右下にも重要対象を置かない
- 構図: 早朝の港から沖へ向かう静かな海景。下部に暗い海面、遠景に水平線、左右端に控えめな岩礁/波紋、中央は深い青緑の呼吸できるネガティブスペース。釣り竿や人物は置かない
- 質感: 絵画的な水面、薄い金色の朝光、濃紺の深度、細かな波の反射。タイトル画面の既存海景と同じ世界観だが、boot時の一枚絵として独立して成立
- Avoid: 文字、ロゴ、英字、日本語、watermark、UI、ボタン、アイコン、人物、魚のクローズアップ、釣り針、船の主役化、派手な夕焼け、白飛び、中央の高コントラスト、黒帯、写真風の看板

## 検証状態

- 代表状態: 通常title（空slot、選択slot 1、1280×720、決定的QA HOME）
- 高リスク状態: occupied / difficulty / overwrite / storage_blocked / invalid_artifact。freeze対象の3slotもbefore/after比較へ含め、モーダル矩形、focus、save安全契約は不動
- 比較: 生成候補→統一処理後product→現行titleのbefore/after、原寸と縮小（320×180相当）。現行に明確に勝たない候補は製品へ配線しない
- 権利記録: U-04 rejected old icon decision record、replacement rights attestation、`docs/31_asset_ledger.md`、licensing README/indexを同一sliceで更新する

## 配布境界と同一状態証拠

- `assets/icon.svg` と `assets/icon.svg.import` は歴史・不採用記録のためrepoへ保持するが、macOS/iOS presetの`exclude_filter`で製品配布から除外する。`.godot/imported/icon.svg-*`を含む旧resourceがrelease manifest/PCKへ入っていないことを`tools/export_artifact_contract.py`で検査し、新製品icon marker、ICNS、Info.plistの`CFBundleShortVersionString`/`CFBundleVersion`=1.0.0も同時に確認する。
- before/afterはbaseline commit `7d3f159e70bcfea4f94d54871afe7c140c766007`をgit archiveした現行UI（QA harnessだけ同一化）と、現行worktreeを同じdeterministic fixtureで実行する。8状態（normal / empty / occupied / 3slot / difficulty / overwrite / storage_blocked / invalid_artifact）についてslot内容・選択状態・UI・表示時刻を一致させ、原寸・比較・縮小を`docs/qa/evidence/title/2026-07-27_u04_same_state_capture_manifest.txt`と同ディレクトリへ保存する。freeze対象の3slot/occupiedを比較から除外しない。
- save fixtureの表示時刻は`TSURI_TITLE_PREVIEW_DETERMINISTIC_MTIME=1`で2026-07-27 09:00:00へ固定する。source→productの拡大率・実寸は本ブリーフ上部の寸法記録、processorのcheck/self-test、採用product本体で確認し、同一bytesのevidence重複コピーは作らない。
