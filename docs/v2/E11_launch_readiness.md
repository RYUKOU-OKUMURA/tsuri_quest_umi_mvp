# V2 / E11. ローンチ準備（販売に耐える外周の構築）

正本: `docs/30_v2_expansion_overview.md`（読む順: docs/30 §4 共通仕様 → 本doc）
前提フェーズ: 実施時期は分割型（下記 §E11-0）。画面実装はE7完了後
状態: E11実装側完了（SETTINGS-AUDIO、SLOT-DELETE UI、DISPLAY、INPUT-COMMON、画面別INPUT全round、正式title exterior/U-04、3スロット、素材台帳基盤、Release Gate 0、ID-01、REL-01最小export回帰、LR-01 v1.0仕様判断、LR-05 preflight統合・初回remediation・成果物env隔離）。入力baselineは0件（13画面すべてfinding 0）。残りはPre-RC／RC／Launch Gateの受入・外部証拠。進行状況はdocs/30 §6、監査追加事項はdocs/45参照

目的: ローンチ対象（E0〜E7＋E10）の外周——設定・セーブ保護・表示・入力・権利・export・製品外装——を販売品質にする。2026-07-10の横断監査結果はdocs/45を正とする。

## E11-0. 実施時期（フェーズ内で時期が分かれる）

| タスク | 実施時期 | 理由 |
|---|---|---|
| E11-5 素材台帳の運用開始 | **即時**（docs/31 作成済み。以後は新素材と同コミットで追記） | 時間が経つほど出所を思い出せなくなる |
| 3スロット | **E3で完了済み** | 旧単一save→slot 1を含め実装済み。E11では回帰対象 |
| E11-7 Release Gate 0の5件 | **2026-07-11確定済み** | 決定値をexport、設定、入力、表示、製品外装へ引き渡す |
| ID-01: user data namespace / OS application ID / store識別子 / 旧save移行 | **2026-07-11完了** | 正式名称変更前に固定し、旧MVP saveを非破壊コピー |
| 最小export spike / 権利証跡 | **E7と並走または先行** | 正式名称変更と最終パッケージの手戻りを防ぐ |
| E11-4・6・EXTERIORの実装 | **2026-07-27実装側完了** | SETTINGS-AUDIO / SLOT-DELETE UI / DISPLAY / INPUT-COMMON / 正式title exterior・U-04 / 最小export回帰を統合済み。Pre-RCの外部証拠・最終受入は別Gateで継続 |

## E11-1. 設定画面（新画面）

- 新画面 `src/ui/settings_screen.gd`「せってい」。導線はタイトル画面＋港画面メニュー
- 項目（最小構成）:
  1. **BGM音量 / SE音量**（スライダー。`AudioServer` のバス操作。現状バス未分離のため `default_bus_layout.tres` に `Master` 直下の `BGM` / `SE` バスを新設し、既存の再生箇所をバス指定へ寄せる）
  2. **フルスクリーン切替**（`DisplayServer.window_set_mode`）
  3. **現在対象の1スロットを削除**（二重確認ダイアログ必須。タイトルからは選択slot、港からはactive slot。slot番号・Lv・プレイ時間を表示）
- 削除対象は当該slotのmain / backup / tmpだけ。削除後は当該runtime stateを初期化してタイトルへ戻し、他2slotと `settings.json` は変更しない。終了時auto-saveで削除slotを再生成しないこと
- 設定の保存は `user://settings.json`（セーブ本体と分離。破損してもゲーム進行に影響させない）
- 子供向けUIなので文字は大きく、項目は増やさない。キーコンフィグはやらない（§E11-7 の入力方針決定に従う）
- 新画面のため `skills/ui-screen-build/` 工程。ただし装飾は既存共通素材の流用を第一候補にし、専用素材は最小限

## E11-2. セーブの販売品質化

1. **将来版guard**: `version > SAVE_VERSION` の対象slotだけ通常ロード・保存を許可せず、そのmain / backup / tmpを変更しない。他2slotは利用可能で、slot切替時にguardを再評価する。対応版が必要なことをUI通知する
2. **セーブ失敗の伝播**: `save_game()` が成功 / 失敗を返し、tmp open・backup rename・final rename失敗を `save_failed(message)` と共通トーストへ伝える
3. **終了時失敗**: 保存失敗でも即quitせず、「再試行 / 保存せず終了」を選べる
4. **意味検証付き候補選択**: 先にdocs/30へversion 1の必須 / 任意key・型・意味範囲・正常な疎save fixtureを定義し、その契約でmain / backupを採用する。疎な旧saveを破損扱いしない。`load_game()`とtitleの`save_slot_summary()`は同じ候補選択結果を使い、表示要約と実ロードを一致させる
5. **旧依頼repair**: load時に未知魚・サメ・ヌシなど達成不能な旧依頼を除去し、正常依頼を維持したまま3件へ補充する
6. **3スロット（決定#17）**: E3で実装済み。`user://slots/<n>/`、旧save→slot 1、backup/tmp分離を回帰対象として維持する
7. チート対策は**しない**（シングルプレイヤー・子供向け。JSON平文を許容する方針を明記）

## E11-3. 表示・解像度

- §E11-7 の確定方針に従い、`stretch/aspect="keep"`＋黒帯へ変更する
- 1280x720に加え、16:10 / 4:3でゲーム領域が16:9のまま維持され、余剰領域が黒帯となることを実スクショで確認する。全画面スクショ比較は既存 visual QA スクリプトに解像度パラメータを足して流用する
- ID-01でGodot user data namespaceを`tsuri_quest_umi`へ固定し、旧`Godot/app_userdata/釣りクエスト ～海釣り編～ MVP`配下のsave artifactを、新側saveが空の初回だけ旧原本保持でコピーする。移行marker・tmp・hash照合により再コピーと上書きを防ぐ
- macOS bundle ID=`net.physical-balance-lab.tsuri-quest-umi`、itch.io予定slug=`tsuri-quest-umi`、store App ID=`未発行`として分離記録済み。bundle IDのpreset配線は `474b0f3e` の最小export回帰へ統合済み
- `config/name`からのMVP除去とruntime version表記は、`474b0f3e` のE11-EXTERIORで統合済み。`title_exterior_check.py` は正式名・version・icon・splash・namespace/runtimeを確認済み
- 正式名、runtime version表記、専用icon、ブートスプラッシュを設定済み。U-04の差し替えiconと権利証拠は同一commitで台帳・監査consumerへ統合済み

## E11-4. 入力

- §E11-7 の確定方針に従い、対応入力は**マウス＋キーボード専用**とし、ゲームパッドには対応しない。ストアページと製品文書にも同じ対応範囲を明示する
- マウスでは全操作対象のクリック到達性、キーボードでは各画面の初期focus・隣接遷移・決定・戻る・disabled項目のスキップと可視focusを実操作で確認する。ゲームパッド操作は検証対象に含めない
- 釣行中の中断（ウィンドウを閉じる）は現行の「ファイト中の魚を失うだけ・進行は直前セーブ済み」を仕様として明文化（対策コード不要）
- INPUT-COMMONは2026-07-15完了。実キー8 action、共通focus / cancel契約、13画面registry、self-test / baseline / strict harnessを統合し、初期の画面別baselineは42件（P1 34 / P2 8）
- 画面別INPUT第1roundは2026-07-15完了。TITLE / FISHING / SHIPYARDを別セッションで実装・独立レビューし、専用smokeと原寸証拠を固定。3画面のfindingを0件にしてbaselineを35件（P1 27 / P2 8）へ更新した
- 画面別INPUT第2roundは2026-07-15完了。SETTINGS / FISHING_SPOTS / SHOPを別セッションで実装・独立レビューし、専用smokeと原寸証拠を固定。3画面のfindingを0件にしてbaselineを24件（P1 18 / P2 6）へ更新した
- 画面別INPUT第3roundは2026-07-16完了。HARBOR / FISH_BOOK / MARKETを別セッションで実装・独立レビューし、動的lock、88操作の図鑑閉路、modal / empty復帰を専用smokeと原寸証拠へ固定。3画面のfindingを0件にしてbaselineを15件（P1 11 / P2 4）へ更新し、release verifier 43対象もgreen
- 画面別INPUT第4roundは2026-07-16完了。STATUS / COOKING / QUEST_BOARDを別セッションで実装・独立レビューし、称号modal trap、調理5状態handoff、依頼の納品/記録報告後の即時入替を専用smokeと原寸証拠へ固定。3画面のfindingを0件にしてbaselineを4件（P1 3 / P2 1）へ更新し、release verifier 46対象もgreen
- 画面別INPUT最終roundは2026-07-16完了。SHARK_PENを単独で実装・独立レビューし、通常、last-stock、locked/empty、A→B→A、マウス/Escape一重を専用smokeと原寸証拠へ固定。13画面すべてfinding 0、入力baselineを0件へ更新し、release verifier 47対象もgreen。`e11_qa_harness_verify.sh` の統合後実測もexit 0で、最終受入はPre-RC／RC側に残す

## E11-5. 権利・台帳（docs/31）

- RIGHTS-01A（出所・入力権利・icon・商標・権利者名）は素材差し替えへ発展し得るためRC固定前に完了する。RIGHTS-01B（notice / Godot由来license / OFL / 質問票の最終成果物確認）は固定したRC exportに対して行う
- `docs/31_asset_ledger.md` の「要記入」をゼロにする（音源10件・AI生成画像の生成手段と商用条件）
- タイトル「釣りクエスト」の商標調査
- `LICENSE.md` の権利者名について、2026-07-18に所有者回答 `奥村 龍晃` または `OKUMURA RYUKOU` を受領した。公開表記は日本語＋ローマ字併記 `奥村 龍晃（OKUMURA RYUKOU）` を推奨するが、exact表記は未確定。予定適用範囲はoriginal source codeとdocumentationで、第三者component・font・service-generated output・project-owned visual/audio assetを除外する。exact表記、非公開原本を確認したU-05 canonical attestation、証拠index同期は未保存のため、placeholderとRIGHTS-01Aのpendingを維持し、証拠なしにcloseしない。U-01〜U-03 / U-05 / U-06 / U-08も外部証拠待ちで、U-04のみ差し替えiconの証拠と配布境界を統合済み
- Godot・font・その他同梱依存を `THIRD_PARTY_NOTICES.md` 相当へ列挙し、必要なlicense本文が最終配布物に含まれることを確認
- 現行 `assets/icon.svg` は2026-07-18に製品不採用を確定。`474b0f3e` で `assets/product/tsuri_quest_product_icon.png` へ差し替え、作者・作成手段・権利者・製品bytesの証拠を台帳・監査へ統合した。`38d02325`（worker source=`a740a25b`）でmacOS/iOS exportから旧source/importを除外し、fresh manifest/PCKの配布境界、version/ICNS、debug/releaseの`CFBundleShortVersionString`/`CFBundleVersion`=1.0.0を確認したためU-04配布境界は完了。U-01〜U-03 / U-05 / U-06 / U-08とRIGHTS-01B/U-07は未完を維持
- 子供向けレーティング（IARC等。チャネル決定後にそのストアの手順で）

## E11-6. チャネル固有要件（§E11-7 の決定後に確定）

- 対象OSごとの `export_presets.cfg` を追加し、debug / release exportを再現可能にする
- ID-01の確定値を使って最小export spikeを行い、bundle IDの実配線、clean user dataでの起動・新規save・再起動読込、旧MVP namespaceコピーを確認する
- launch candidateでは成果物hash、Godot版、対象OS、対象OS / チャネルで必要な署名 / 公証状態を記録する
- `tools/release_verify.sh`相当で全smoke / audit、未説明ERROR、save移行、export起動を1コマンド化する。対象は固定本数を埋め込まず、manifest / 自動列挙で追加sceneを取りこぼさない。`c6eb9130` で本体前のpreflight（release verifier self-test → E11 harness → settings isolation）とprocess-group回収を統合し、`ec1157b6`で未説明ERROR/WARNING拒否、runner自身SIGTERMの子process group回収、初回TERM送信のBaseException保護を追加した。`ba6050b9`で成果物envをpreflight子processとself-test内部fixtureから隔離した。通常／bogus／既存形式poisoned env self-test、E11 harness 47、settings isolation、validateはgreen。固定RCでの全runner実行は未完

| チャネル | 追加要件の例 |
|---|---|
| Steam | ストアページ素材、**AI生成コンテンツの開示申告**（Valveのコンテンツ調査。画像=OpenAI・音源=Suno を申告、ストアページに表示される。docs/31 §4）、実績（任意）、クラウドセーブ（任意。3slotのmain / backup / tmpとsettingsのうち同期対象を別途決定）、Steam Deck 動作確認（16:10表示と入力） |
| itch.io | ストアページ素材のみ。最小 |
| モバイル | タッチ入力対応（大工事）・ストア審査・IARC必須。**本V2スコープでは非推奨** |

## E11-7. Release Gate 0（2026-07-11確定）

| # | 項目 | 決定内容 | 決定日 |
|---|---|---|---|
| 1 | 初回販売チャネル | itch.io | 2026-07-11 |
| 2 | 対象OS / 配布形式 | macOS Universal（Apple Silicon＋Intel） | 2026-07-11 |
| 3 | 対応入力 | マウス＋キーボード専用（ゲームパッド非対応） | 2026-07-11 |
| 4 | 非16:9の表示方針 | `keep`＋黒帯 | 2026-07-11 |
| 5 | 正式名称 / version表記 | 「釣りクエスト ～海釣り編～」/ v1.0.0 | 2026-07-11 |

セーブスロット数は決定#17の3スロットで解消済み。上表はdocs/30決定#20と同期する。ID-01ではuser data namespace=`tsuri_quest_umi`、macOS bundle ID=`net.physical-balance-lab.tsuri-quest-umi`、itch.io予定slug=`tsuri-quest-umi`、store App ID=`未発行`を正式名称とは別に固定し、旧MVP namespaceの非破壊コピー移行を実装した。`config/name`の正式名称反映、runtime version、bundle preset、専用icon、ブートスプラッシュは `474b0f3e` で統合し、title exterior checkと最小export回帰で確認済み。macOSの最低対象ハードウェア / 性能計測の基準機も、PERF-RELEASE着手前の別技術判断として記録する。

### E11-7.1. macOS署名・公証（2026-07-18確定）

- 初回itch.io直接配布版のRCは、`Developer ID Application`で`.app`を署名し、Hardened Runtimeを有効化し、`notarytool`によるApple公証を通した後、署名済み`.app`へticketをstapleして検証し、その後に最終配布ZIPを作る。この4点をRC必須ゲートとし、いずれかが欠ける成果物を発売版としない
- 2026-07-18時点ではApple Developer Program**未加入**、`Developer ID Application`証明書**未発行**。加入、証明書発行、署名・公証実行、staple済み成果物の検証証拠は外部pendingであり、完了を推定しない
- 未署名・未公証exportは最小export spike、ローカルsmoke、QAには使用できるが、RC固定および発売判定には使用しない。証明書・秘密鍵・Appleアカウント情報はrepositoryへ保存しない

## E11-8. 並列実装構成

共有ハブを持つ実装は、次のsettings spineとして単一ownerが直列統合する。

`E11-SETTINGS-AUDIO → E11-SLOT-DELETE UI → E11-DISPLAY → E11-INPUT-COMMON → E11-EXTERIOR（実装側完了）`

- `E11-SLOT-DELETE`のbackend（`player_progress.gd`とsave smoke）だけはstateレーンが先行できる。settings側は公開APIを消費し、同じファイルを触らない
- `E11-INPUT-COMMON`はゲームパッド採用時だけの任意briefではない。確定済みの**マウス＋キーボード**範囲に対し、全画面のinitial focus、隣接遷移、決定、戻る、disabled skip、可視focusを監査する必須sliceとする
- INPUT-COMMON後、失敗画面を1画面1briefへ分けて並列修正する。`title_screen.gd`と`settings_screen.gd`はsettings spineが保持する
- 最小export担当は `export_presets.cfg` / `export_launch_smoke.*`、release verifier担当はmanifest / runner / CIを所有する。`release_verify.sh`やexport smokeを二重所有しない
- 権利担当は配布要件を最小export担当へ渡し、`export_presets.cfg`を直接編集しない
- `project.godot`は最小export完了後にsettings spineへownerを渡し、EXTERIOR後に最終export担当へ戻す
- EXTERIORでicon / splashを追加・差し替えるcommitは、権利担当を止めて`docs/31`もsettings spineへownerを移し、素材と台帳を同じcommitへ入れる
- 共有ハブを編集しないinput audit harness、visual QA matrix、権利証跡、release verifier、製品文書草案はspineと並列化できる

詳細なwave、owner移譲、RC Gateはdocs/30 §6を正とする。

## E11-9. slice別touch / E11実装DoD

ID-01で固定した `project.godot` の `config/use_custom_user_dir=true` と `config/custom_user_dir_name="tsuri_quest_umi"` は**freeze**とし、E11では編集しない。旧namespace移行は回帰確認だけを行う。

| slice | 触ってよいファイル |
|---|---|
| E11-SETTINGS-AUDIO | `src/ui/settings_screen.gd`（新設）、`src/ui/title_screen.gd`、`src/ui/harbor_screen.gd`、`src/main.gd`、`src/ui/screen_base.gd`、`src/ui/components/catch_fanfare.gd`、`default_bus_layout.tres`（新設）、`tools/settings_smoke.gd` / `.tscn`（新設） |
| E11-SLOT-DELETE backend（state owner） | `src/autoload/player_progress.gd`、`tools/save_system_smoke.gd`、`tools/save_system_verify.sh` |
| E11-SLOT-DELETE UI（settings spine） | `src/ui/settings_screen.gd`、`src/ui/title_screen.gd`、`src/main.gd`、`tools/settings_smoke.gd` / `.tscn` |
| E11-DISPLAY | `src/ui/settings_screen.gd`、`project.godot`（表示設定だけ）、`tools/settings_smoke.gd` / `.tscn`、解像度別preview / visual QA script |
| E11-INPUT-COMMON | `project.godot`（input mapだけ）、`src/ui/screen_base.gd`、`tools/e11_input_focus_probe.gd` / `.tscn`、`tools/e11_qa_harness_verify.sh` |
| INPUT-<SCREEN> | 監査で失敗した1画面のscreen / smoke / QA / evidenceだけ。1画面1brief |
| INPUT-FISHING例外 | `src/ui/fishing_screen.gd`、画面所有の入力component（`fight_hud.gd` / `catch_fanfare.gd`）、専用input smoke、釣行QA / evidence。custom `Rect2`とFIGHT press/releaseを実viewport eventで検証するため |
| E11-EXTERIOR | `project.godot`（name / version / icon / splashだけ）、`src/ui/title_screen.gd`、製品icon / splash、title preview / visual QA / QA、owner移譲中の`docs/31_asset_ledger.md` |

REL-01の `export_presets.cfg` / export smokeと、QA-RELEASEのmanifest / runner / CIはE11実装sliceのtouch範囲に含めない。docs/30 §6の別レーンで実装し、E11 Gateでは回帰結果だけを受け取る。
QA-RELEASEのRC証跡は、全smoke完了後のdebug/release `.app` をdirectory・file・symlink・mode・file hashまで列挙したcanonical manifestとlive treeの一致を必須とする。PCK / pack manifestだけの旧証跡は再exportする。

E11実装DoD:

1. `settings_smoke`: BGM / SE音量とfullscreenの変更→保存→再起動相当→復元、破損`settings.json`の初期値復帰
2. 対象1slotの二重確認削除、main / backup / tmp削除、他slot / settings不変、削除slot非再生成
3. `save_system_verify.sh`: 3slot、旧save→slot 1、ID-01 namespace移行、future版guard、意味破損main→backup、書込失敗、旧依頼repair
4. 1280×720 / 16:10 / 4:3の全画面runtime visual QAで`keep`＋黒帯を確認
5. マウス＋キーボードのinitial focus・隣接遷移・決定・戻る・disabled skip・可視focusを全画面で確認
6. 正式名 / v1.0.0 / icon / splashをruntime titleと最小export回帰で確認。`474b0f3e` でU-04の差し替えicon採否・証拠・製品配線を統合し、`38d02325`で旧icon配布除外・version/ICNS・8状態同一条件証拠をremediation済み
7. SAVE-02のセーブ失敗トーストと終了時「再試行 / 保存せず終了」を回帰確認
8. settings smoke、save回帰、対象visual QA、`./tools/validate_project.sh`がgreen

release verifier最終実行、RIGHTS-01A/B全体、製品文書、性能/soak、9セル受入、署名/公証、配布はE11実装DoDへ含めない。docs/30 §6のPre-RC / RC / Launch Gateで管理する。

## E11-10. 2026-07-27統合後の実測

`HEAD=474b0f3e201d8385a92a330430913482b72de3c1`、Godot `4.7.stable.official.5b4e0cb0f` で、コード・素材を変更せず次を実行した。全てexit 0で、負fixture由来のFAIL／ERRORログは各self-testの期待経路である。

| 実測 | 結果 | 確認内容 |
|---|---|---|
| `python3 tools/process_title_exterior_assets.py --check` | pass | icon/splash source→product hashとscaleを確認 |
| `python3 tools/process_title_exterior_assets.py --self-test` | pass | `title_exterior_assets: self-test ok` |
| `python3 tools/title_exterior_check.py` | pass | name/version/icon/splash/namespace/runtime all pass |
| `python3 tools/release_verify_self_test.py` | pass | preflight固定順・process-group回収・atomic report・HOME/engine/warning契約を自己検証 |
| `./tools/e11_qa_harness_verify.sh` | pass | 13画面、baseline再現性、strict pass/finding/harness-error契約、release tests=47 |
| `./tools/settings_isolation_self_test.sh` | pass | settings isolation self-test: ok |
| `./tools/export_launch_verify.sh` | pass | debug/release `.app`、create/reload/migration、各bundle manifest 11件、PCK hash一致を確認。source commit=`474b0f3e201d...` |
| `git diff --check` | pass | 空出力・exit 0 |

この実測はE11実装側と最小export回帰の完了根拠であり、固定RCの全verify、RIGHTS-01B、TARGET-01、Apple加入・証明書・署名・公証・staple、性能/soak、9セル、DOCS-RELEASE最終close、配布の完了根拠ではない。

## E11-11. 2026-07-28初回remediation実測

- **LR-05**: 元統合 `c6eb9130` に対する `ec1157b6` を確認。preflightはexit 0だけでなく未説明ERROR/WARNINGを拒否し、runner自身のSIGTERMでも子process groupを回収する。初回TERM送信を含むcleanupはBaseException保護内で、negative/interrupt fixtureとself-testはgreen。固定RC `--rc` と最終配布物verifyは未完
- **E11-EXTERIOR / U-04**: 元統合 `474b0f3e` に対する `38d02325`（worker source=`a740a25b`、同一remediation内容）を確認。macOS/iOS exportから旧`assets/icon.svg(.import)`を除外し、fresh macOS release manifest/PCKで旧source/import/CTEX 0、新icon markerあり、ICNS維持、debug/release Info.plistの`CFBundleShortVersionString`/`CFBundleVersion`=1.0.0を確認した。`7d3f159e`基準の8状態before/afterを決定的mtimeで再captureし、3slot/occupiedを含む現行UI・slot内容・表示時刻の一致、boot通常runはrun固有、明示publisherのみatomic persist、並列fixtureをgreen確認した。U-04配布境界は完了として扱うがRIGHTS-01A全体／RIGHTS-01B/U-07は未完
- **レビュー／QA**: 独立review P0〜P3 0。targeted QA、validate、save、title input、main navigation、exportはgreen。初回Godot signal11 runは証拠不採用とし、別fresh rootの成功runだけを採用した

## E11-12. 2026-07-28 LR-05成果物env remediation実測

- **不採用attempt**: 初回統合後attempt `a078bb14` はfresh export自体はPASSしたが、成果物env付きskeleton verifierがpreflight 1本目で停止した。外側`TSURI_EXPORT_ARTIFACT_LOG`／`TSURI_EXPORT_VERIFY_LOG`が`release_verify_self_test.py`内部fixtureへ漏れ、実成果物sourceとfixture sourceが衝突して`KeyError: tests`へ連鎖した。`/private/tmp/tsuri_release_verify_final_a078bb14_20260728_0100/release_verify_report.json` はstatus=failed、source/manifest stableの失敗証拠であり、PASS根拠には採用しない
- **remediation**: worker source=`d6d2b771`、main=`ba6050b988de2fec629f9172c1be411b1c614289`。outer本体は成果物envを消費したまま、preflight各子processから2変数を除去し、self-test直接起動時も外側envを内部fixtureへ漏らさない。通常／bogus／既存形式poisoned env self-test、E11 harness 47、settings isolation、validate、独立review P0〜P3 0を確認
- **fresh export**: `/private/tmp/tsuri_quest_umi_export_envfix_ba6050b9_20260728_0130` がPASS。source tree=`c6581fcaca9a1017a4f4bf3a30f94e34aaeef0ef`、release pack 1003、debug/release PCK hash一致=`777a4b8f0c3084dd265c7041dddb140ce75798675435186952445ee283b7b15f`、artifact contract pass
- **成果物env付きskeleton verifier**: `/private/tmp/tsuri_release_verify_envfix_ba6050b9_20260728_0130/release_verify_report.json` は`skeleton_passed`。preflight 3本全pass、validation pass、discovery 47、passed 45／covered_by_save_system_verify 1／pending_rc_evidence 1、export_evidence=consumed、source/manifest stable、未説明ERROR/WARNING 0、残留process 0。`--rc`ではないため、固定RC full verify、同一RCの署名／公証／最終hash、RIGHTS-01B、性能/soak、9セル、最終ZIP、Pre-RC／RC／Launch Gate／releaseは未完
