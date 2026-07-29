# タイトル画面 QA判断ログ

最終更新: 2026-07-28 / 状態: E7 freeze維持、INPUT-TITLE収束済み、E11-EXTERIOR/U-04完了
参照: `docs/14_opening_title_showcase.md` の採用構成、および通常状態の現行runtime
QA更新コマンド: `./tools/title_visual_qa.sh`

## 1. freeze値（正本）

| 項目 | 値 | 場所 | 理由・備考 |
|---|---|---|---|
| 通常状態 | 3slot＋状態欄＋「つづきから」＋「ゲームを始める」 | `src/ui/title_screen.gd` | 既存構成を維持 |
| セーブ領域利用不可状態 | 3slotすべて「利用不可（再起動）」、状態欄と主ボタンに再起動案内 | `src/ui/title_screen.gd` | 旧saveを空slotと誤認させない |
| 利用不可時の操作 | slot選択・続き・新規開始をdisabled | `src/ui/title_screen.gd` | 移行不整合中のload / save / resetを防ぐ |
| 不正artifact状態 | 対象slotを「セーブ破損（利用不可）」、状態欄を「セーブ破損。原本は変更していません」と表示 | `src/ui/title_screen.gd` | 一過性signalに依存せず、破損原本を空slotと誤認させない |
| 不正artifact時の操作 | 対象slotの続き・新規開始をdisabled。他の正常slotは利用可能 | `src/ui/title_screen.gd` | 明示的な安全操作なしの原本上書きを防ぐ |
| 固定アンカー | ロゴ、魚、menu枠、3slot、下段2ボタンの既存矩形 | `src/ui/title_screen.gd` | ID-01ではfreeze値を再オープンしない |
| 難易度選択 | やさしい／ふつう／むずかしいの3択＋キャンセル | `src/ui/title_screen.gd` | 新規開始時のみ。既存title画像スキンを再利用 |
| 上書き最終確認 | 難易度選択後に1回。slot番号／Lv／プレイ時間／選択難易度／不可逆警告を表示 | `src/ui/title_screen.gd` | 初期focusはキャンセル。二段階確認禁止 |
| モーダルfocus | 表示中は背面slot／下段ボタンを`FOCUS_NONE` | `src/ui/title_screen.gd` | Tab／方向キーの背面漏れを防止 |
| 通常focus graph | 選択中slotを初期focusとし、3slot／有効な続き・新規開始／設定を上下左右・Tabで循環 | `src/ui/title_screen.gd` | disabled操作を候補から除外。storage blocked時は設定だけを安全な初期focusにする |
| モーダル復帰 | 難易度は「ふつう」、上書き確認は「キャンセル」を初期focusとし、決定／戻る後は呼び出し元の新規開始へ復帰 | `src/ui/title_screen.gd` | modal表示中は候補scopeを置換し、1入力1回を共通cancel契約で消費 |
| 製品外装配線 | 正式名「釣りクエスト ～海釣り編～」、runtime `v1.0.0`、製品icon、boot splash | `project.godot` / `src/ui/title_screen.gd` | U-04で追加。既存titleの固定アンカー・3slot・ボタン・focus graphは不動 |

## 1.1 E11-EXTERIOR/U-04 freeze・採否

- 不動値: 既存titleのロゴ、魚、menu枠、3slot、状態欄、下段2ボタン、全focus契約、モーダル矩形、Palette/GameFonts、`config/use_custom_user_dir=true`、`config/custom_user_dir_name="tsuri_quest_umi"`。
- 採用icon: `assets/product/tsuri_quest_product_icon.png`。1024×1024 RGB、魚＋釣り針＋波の主シルエットが縮小時にも読めるため採用。
- 採用splash: `assets/product/tsuri_quest_product_splash.png`。1920×1080 RGB、中央safe areaへruntime titleを置ける文字なし海景のため採用。
- 不採用: 旧 `assets/icon.svg`。U-04 rejected decisionとして保存し、製品配線から外した。新候補は同一状態比較でtitle本体のレイアウトを変えず、外装要件を満たしたため採用。
- 生成/処理: 2026-07-27にbuilt-in imagegenへテキストプロンプトのみを入力し、第三者画像・reference画素を使わず生成。`tools/process_title_exterior_assets.py` でsource→productを決定的正規化。
- 永続証拠: `2026-07-27_u04_same_state_capture_manifest.txt` に記録したbaseline commit `7d3f159e70bcfea4f94d54871afe7c140c766007`をgit archiveしてbeforeを新規生成し、同じ固定source/procedure・同じ保存データ・同じmtime（2026-07-27 09:00:00）でafterを生成した。`normal / empty / occupied / 3slot / difficulty / overwrite / storage_blocked / invalid_artifact`の8状態について、原寸before/after、before_after比較、縮小比較を保存している。manifestにはafter側のclean commitのHEAD/treeと共有title preview harness blobを記録し、capture開始時とpublish直前にclean/source不変を検査する。publishはprivate transactionで全生成・検証後にcommitし、通常失敗・割り込み時は既存before/after/comparison/manifestをrollbackする。特にfreeze対象の3slotとoccupiedは、設定ボタンを含む現行UI、slot内容（3slotはLv12/Lv5/Lv28、occupiedはslot1 Lv12）、選択状態、最終保存表示時刻（07/27 00:00）が左右一致することを実画像で確認した。過去画像の再利用はない。runtime rasterは同一source/procedureでもbyte/pixel決定的ではないため、manifestの保存32枚SHA-256で今回のexact batchを特定する。
- 実外装証拠: `2026-07-27_u04_boot_splash_runtime.png` は実起動時のGodot window capture（1回の起動で6 frameを採取し最小差を採用、独立2 runともmean difference=8.40）、`2026-07-27_u04_product_icon_shrink.png` は128/64/32pxの縮小実寸比較。product icon/splashの原寸は採用製品本体と台帳hashで監査し、同一bytesの重複QAコピーは残さない。
- provenance更正（2026-07-28）: 中間batch（`after_head=e8aa43e8`、commit `205b8e1d`）は旧保存との比較用に一度生成したが、同じe8 clean source/procedure/harness/mtimeから独立captureしたfresh#1/fresh#2がbyte-identical 0/32、decoded pixel-identical 0/32、差分pixel 44,738、最大channel差53だったため、pixel/byte決定性を主張できず最終正本には採用しない。中間batchと旧保存32 PNGの比較はbyte-identical 2/32、decoded pixel-identical 2/32、差分pixel 48,990/33,177,600、最大channel差53だった。正式な保存batchは、SHA-256列挙helperを含むclean source `after_head=34cdcc83bac6a83b827a720485df40ed1aa2e800`（tree `d0f44ba56b20c51a2767e435a0028ba143cd2071`）から8状態を再captureした32枚である。前回中間保存batchとの比較はbyte-identical 0/32、decoded pixel-identical 0/32、差分pixel 44,535、最大channel差53だった。source/procedure/provenanceは固定だがruntime rasterのbyte/pixel決定性は主張せず、正式batchのexact 32 bytesをmanifestのSHA-256 blockで固定する。3slot/occupiedを含む同一UI・同一固定mtimeの比較はこの正式batchを正本とする。
- 永続化経路: 通常の `tools/title_visual_qa.sh` はrun固有 `/tmp/tsuri_title_qa_outputs*`だけを保持し、`TSURI_TITLE_VISUAL_QA_PERSIST`を含む環境変数で固定日付evidenceを更新しない。明示wrapper `tools/title_exterior_visual_qa_persist.sh` はlive after画像を逐次copyせず、`tools/title_exterior_same_state_capture.sh` の決定的mtime（2026-07-27 09:00:00）・baseline `7d3f159e`・8状態before/after一括publishを正規経路として呼び出す。失敗時のtracked hash不変とwrapper委譲は `tools/title_exterior_visual_qa_persist_contract.sh`、通常QAの出力保持と旧persist flag無効化は `tools/title_visual_qa_output_contract.sh` でfixture確認済み。
- 同一状態contractのdirty/failure/parallel fixtureは各run固有のdetached worktreeへ隔離し、main checkoutの33対象evidence hashを開始・終了で照合する。fixture自身の相互rollbackやdirty marker共有を証拠に混入させない。
- persistのlate descendant scanは、既登録で保存identityが一致するreparent済みchildをownedとして継続し、未登録の同PGID live siblingはsignalせずrc125/fail-closed（recovery保持）とする。既存production関数を直接通す focused tri-state contract (`tools/title_exterior_persist_late_descendant_contract.sh`) で、owned ancestry・PPID=1 reparent・unverified sibling・gone processを確認する。
- boot capture経路: `tools/title_exterior_boot_capture.sh` の通常実行は `/private/tmp/tsuri_title_exterior_boot_splash.<run-suffix>.png` と同suffixのlogへ保存し、tracked evidenceへ書き込まない。`tools/title_exterior_boot_publish.sh`だけが専用run出力をcanonical evidenceへatomic publishする。2並列通常run、tracked hash不変、並列atomic publish、tracked target直接指定拒否を `tools/title_exterior_boot_publish_contract.sh` で確認済み。

## 2. 不採用・再試行禁止リスト

| 案 | 却下理由 | 判断日 |
|---|---|---|
| 移行失敗時も空slotとして表示する | 旧save消失と誤認し、新規開始を誘発する | 2026-07-11 |
| 起動時の一過性toastだけで通知する | autoload初期化時は画面側のsignal接続前で、通知を見落とす | 2026-07-11 |
| 不正artifactを「空き」と表示して新規開始を許可する | 原本上書きと正常backup喪失を誘発する | 2026-07-11 |

## 3. 微調整カウンタ

| パラメータ | 回数 | 直近の変更内容 | 状態 |
|---|---:|---|---|
| 装飾パス累計 | 0 | 素材・配色・座標は変更なし | freeze |
| 利用不可文言 | 1 | 既存slot / 状態欄 / 主ボタン内へ収めた | freeze |
| 不正artifact文言 | 1 | 既存矩形を動かさず、状態欄のellipsisを解消する短文へ収束 | freeze |
| E7モーダル説明幅 | 1 | hard説明が1行に収まるよう新規モーダルのみ拡幅 | freeze |
| INPUT-TITLE操作状態 | 1 | 共通focus styleと状態別focus scopeを配線。矩形・素材・文言は不動 | freeze |

## 4. 暫定判定・再検証TODO

なし。Godot 4.7の1280x720実スクショで確認済み。

## 5. 現在の残ギャップ

- E11-EXTERIOR/U-04のtitle外装は完了。U-01/U-02/U-03/U-05/U-06/U-08、U-07のexport包装はこの画面sliceの対象外。

## 6. E7状態契約（freeze）

- 局所uplift: E7仕様で確定済みの難易度選択／上書き最終確認ブロックだけを新設する。
- 存在する領域: 背景スクリム、共通画像スキンのモーダル、3難易度ボタン、キャンセル、使用済みslotのみ最終確認。
- 存在しない領域: 旧上書き確認→難易度→再確認の二段階、難易度の後日変更、倍率の重複詳細表示、新規PNG。
- 主操作: 選択slotの新規開始難易度を1つ選ぶ。補助操作はキャンセル。上書き最終確認の初期focusはキャンセル。
- 状態対応: emptyは選択後すぐreset、occupiedは選択後にslot番号／Lv／プレイ時間／難易度／不可逆警告の5項目を含む1回の最終確認。storage blocked / future guarded / invalid artifactはモーダル非表示でreset不可。
- 固定アンカー: ロゴ、魚、menu枠、3slot、状態欄、下段2ボタンの現行矩形。可変領域は画面中央のオーバーレイのみ。
- 素材/runtime分担: title/commonの既存画像スキンが枠・ボタン質感、Palette/GameFontsとGodot runtimeが文言・選択状態・フォーカス・スクリムを担う。
- 動かす値: 新規モーダル内の矩形と内部余白のみ。不動freeze: 既存画面の全矩形、素材、配色、フォント、安全遮断契約。
- INPUT-TITLE追加契約: 通常／storage blocked／future guard／invalid artifact／difficulty／overwriteごとにfocus候補を置換する。slot選択、続き、新規開始、設定、modal操作の既存導線とマウスclickは維持し、disabled操作はfocus graphへ含めない。

| 状態 | 固定seed/データ | 表示/非表示 | 固定アンカー | 可変領域 | evidence出力 | smoke契約 |
|---|---|---|---|---|---|---|
| empty | 3slot空 | 通常UI | 既存全矩形 | slot文言のみ | `title/2026-07-12_e7_empty.png` | 選択のみで保存しない |
| occupied | slot1=Lv12/12時間34分 | 通常UI | 同上 | slot文言のみ | `title/2026-07-12_e7_occupied.png` | 旧確認は先に出ない |
| 3slot | 3slotすべて使用済み（Lv/時間/難易度差） | 通常UI | 同上 | slot文言のみ | `title/2026-07-12_e7_3slot.png` | 選択slot以外のartifact不変 |
| difficulty | slot1選択 | 3択モーダル | 背面の既存全矩形 | モーダル | `title/2026-07-12_e7_difficulty.png` | 3IDとcancel、安全状態での非表示 |
| overwrite | slot1=Lv12/12時間34分、hard | 5項目最終確認 | 背面の既存全矩形 | モーダル | `title/2026-07-12_e7_overwrite.png` | 確認1回、cancel初期focus、確認後開始 |

## 7. 判断ログ（直近パスのみ）

2026-07-27 E11-EXTERIOR/U-04を採用。正式製品名を`project.godot`へ設定し、versionを`1.0.0`、runtime version文言を`v1.0.0 / Godot 4.7`へ更新。新規iconは魚＋釣り針＋波の主シルエット、splashは中央safe areaを持つ文字なし海景として、built-in imagegenのテキストプロンプトのみから生成し、`tools/process_title_exterior_assets.py`で統一処理した。旧`assets/icon.svg`はrejected decision、差し替えrights attestation、source/product SHA-256を`docs/qa/evidence/licensing/`へ保存。Godot 4.7・1280×720で`7d3f159e` baseline archiveと現行runtimeを同一deterministic harnessから再captureし、通常、empty、occupied、3slot、difficulty、overwrite、storage blocked、invalid artifactの8状態をbefore/after同一状態で比較した。特に3slot/occupiedの設定ボタン、slot内容、保存表示時刻を一致させ、縮小比較も永続保存。別経路で実起動boot splashとicon 128/64/32px縮小を撮影・実寸検査した。既存titleの全矩形、3slot、ボタン、focus、save安全契約は不動。

2026-07-15 INPUT-TITLE局所upliftを採用。動かしたのはfocus候補scope、隣接graph、初期focus、modal cancel／復帰だけで、ロゴ、魚、menu枠、3slot、下段2ボタン、設定ボタン、モーダルの全矩形・素材・配色・フォント・save安全契約は不動。実`InputEventKey`と実viewport mouse eventの専用smokeで、通常、storage blocked、future guard、invalid artifact、difficulty、overwriteを検証し、disabled skip、全enabled到達、決定1回、modal背面遮断、cancel後の新規開始focus復帰、mouse click回帰を確認した。E11 strict findingはタイトル3件から0件。原寸証拠は`docs/qa/evidence/title/2026-07-15_input_normal_settings_focus.png`と`docs/qa/evidence/title/2026-07-15_input_overwrite_cancel_focus.png`。`./tools/title_visual_qa.sh`、`title_input_smoke.tscn`、`./tools/save_system_verify.sh`、`./tools/validate_project.sh`はgreen。`./tools/e11_qa_harness_verify.sh`は入力probe自体を通過し、共有`release_test_manifest.txt`へ新規smokeを登録する親統合作業だけを残す。

2026-07-12 E7局所upliftを採用。empty / occupied / 3slot / difficulty / overwriteの5状態をGodot 4.7・1280x720で実撮影し、hard説明と5項目最終確認に見切れ・省略・重なりなし。既存title矩形、素材、storage blocked / future guarded / invalid artifact契約は不動。smokeで空slotの保存成功後遷移、SAVE-02失敗時の非遷移、確認1回／5項目／cancel初期focus、背面focus遮断、他2slotのmain/backup/tmp不変を固定。証拠は`docs/qa/evidence/title/2026-07-12_e7_*.png`、主比較は`2026-07-12_e7_difficulty_compare.png`と`2026-07-12_e7_overwrite_compare.png`。

2026-07-11 ID-01の高リスク状態としてセーブ領域利用不可を追加。「移行失敗を空slotに見せない」だけを変更し、既存レイアウト、素材、配色、フォント、通常状態の導線は不動とした。通常状態と同じ1280x720・同じ矩形で比較し、3slot、状態欄、主ボタンの文言に見切れ・重なりがなく、全操作がdisabledになることを実スクショとsmokeで確認した。採用証拠は`docs/qa/evidence/title/2026-07-11_id01_storage_blocked.png`、比較は`docs/qa/evidence/title/2026-07-11_id01_storage_block_compare.png`。通常状態へ戻すとslotと主ボタンが再度有効になる契約もsmokeで固定した。

2026-07-11 SAVE-03の高リスク状態として、main / backupの両方に不正artifactがあるslotを追加。局所upliftとして、動かす対象をslot文言・状態欄文言・disabled契約だけに限定し、ロゴ、魚、menu枠、3slot、下段2ボタンの矩形、素材、配色、フォント、通常状態は不動とした。初回実スクショで詳細文のellipsisをP1として検出し、状態欄を「セーブ破損。原本は変更していません」へ短縮。1280x720再撮影で見切れ・重なりなし、続き／新規開始disabled、他slotの通常表示を確認した。採用証拠は`docs/qa/evidence/title/2026-07-11_save03_invalid_artifact.png`、比較は`docs/qa/evidence/title/2026-07-11_save03_invalid_artifact_compare.png`。
