# ローンチ基盤コードレビューと長期リファクタ方針

最終更新: 2026-07-28

対象基準: `cdf14c79`（E11-DISPLAY統合直後）
LR-01仕様判断基準: `7d3f159e`（`dd70c322`のセーブ境界修正を含む）
統合後同期基準: `474b0f3e`（E11外装・U-04）／`c6eb9130`（LR-05 preflight・process-group回収）／`38d02325`（E11配布境界remediation）／`ec1157b6`（LR-05判定・SIGTERM回収remediation）／`ba6050b9`（LR-05成果物env隔離remediation）

位置づけ: ローンチ直前のbehavior-preserving整理と、ローンチ後も拡張を続けるための構造課題を分離した監査記録。発売進捗の正本は `docs/30_v2_expansion_overview.md` §6、UI判断の正本は `docs/19_ui_production_playbook.md` と `docs/qa/` のまま変更しない。

## 1. 結論

2026-07-13のリファクタレビュー時点の当時記録では33件のrelease test discovery、セーブ破損・移行fixture、素材所有監査、画面別visual QAを持ち、ローンチ後の拡張を始められる水準にあった。統合後の現行release verifierは47対象へ拡張されている。一方、長期運用上の最大リスクは `PlayerProgress` への責務集中である。状態、取引、save schema、候補選択、原子的I/O、namespace移行の接続が1ファイルに集まり、新しい保存フィールドの追加時に複数箇所を同期する必要がある。

今回の判断は次のとおり。

- 到達不能コード、重複helper、検証のfalse green、独立したpause不具合は今すぐ除去する。
- UIのfreeze値、ゲームバランス、画面構成、素材は動かさない。
- セーブcodec/repository分割と乱数domain分離は、公開APIを維持した小スライスへ分ける。一括書き換えはしない。
- E11のINPUT-COMMON / EXTERIORと固定RCを優先し、構造変更をRCへ無制限に持ち込まない。
- LR-01はv1.0では、現行の共通`save_failed`通知、操作成功と保存失敗の別経路、終了時再試行、港の保存失敗時遷移抑止でcloseする。`dirty` / `persisted`契約は実装せず、ローンチ後の独立sliceへ送る。
- `474b0f3e` でE11実装側（設定・セーブ・表示・入力・正式外装/U-04・最小export回帰）は統合済み、`38d02325`で旧icon配布除外・version/ICNS・8状態同一条件証拠をremediationした。`c6eb9130` でLR-05のpreflight／process-group回収を統合し、`ec1157b6`で未説明ERROR/WARNING拒否とrunner自身SIGTERM時の回収・初回TERM送信のBaseException保護をremediation、`ba6050b9`で成果物envをpreflight子processとself-test内部fixtureから隔離した。ただしこれはPre-RC、固定RC、Launch Gate、v1.0 releaseの完了ではない。

## 2. リファクタ前ベースライン

2026-07-13、Godot `4.7.stable.official.5b4e0cb0f`、clean worktreeで確認した。

- docs/26記載のUI smoke 10件: 全green
- `./tools/save_system_verify.sh`: green
- `./tools/validate_project.sh`: green
- `src/**/*.gd`: 34,524行
- 既知の非阻害診断: headless終了時のObjectDB/resource cleanup、任意ObjectDB snapshot directory作成失敗、セーブ負fixtureの警告とJSON parse error

本番HOMEは使わず、全て `/tmp` 配下の隔離HOMEで実行した。

## 3. 今回完了したスライス

| ID | concern | commit | 結果 |
|---|---|---|---|
| LF-01 | 到達不能UIと未使用helper | `2521f39e` | 釣り場選択の旧completion UI、定義だけのprivate helper、対応する未使用Palette定数を削除。570行純減 |
| LF-02 | hit stopのpause所有権 | `6e8bc292` | 0秒をno-op化し、既存pauseを解除しない契約と重複呼出を専用smokeへ固定 |
| LF-03 | visual QA false green | `aed15646` | 1280x720 / mode / alpha / content / 分散を共通検査。透明・真黒・単色・誤サイズ・誤mode負fixtureとstale capture除去を追加 |
| LF-04 | 画面横断helper重複 | `8c4528bb` | テクスチャ59呼出を `ShowcaseAssets.load_texture()` へ統一。プレイ時間・金額formatも既存共通helperへ統合 |
| LF-05 | 調理フロー旧Visual | `3d353b03` | 現行PNGへ置換済みの未生成classと常時非表示fallbackだけを削除。調理freezeと5状態の見た目は維持 |
| LF-06 | visual QAレビュー追補 | `aaa674c6` | runtime生成referenceと釣具店expanded状態も共通検査へ接続。平均alpha / opaque比で半透明全面画像を拒否 |
| LF-07 | 魚catalog完全性 | `988d9ab9` | 固定件数を持たず全catalog魚からsheet / cardとファイト必須metadataを検証するrelease testを追加 |

2026-07-13時点の当時記録では、実装後の `src/**/*.gd` は33,476行で、基準から1,048行減り、release manifest / discoveryは33 / 33で一致していた。現行の統合後release verifierは47対象で管理し、固定RCの全runner verifyは未完である。

## 4. 残る構造課題

### LR-01: 進行変更と保存結果の契約

優先度: **仕様判断済み（v1.0 close）**

#### v1.0で採用する契約

`sell_fish`、`sell_fish_batch`、`feed_shark`、`deliver_quest`、`cook_and_eat`、購入、釣行開始、時間帯選択などは、runtime状態を変更した後に `save_game()` を呼ぶ。v1.0では次の既存契約をそのまま採用し、LR-01をcloseする。

- 操作結果は操作自体の成功を返し、保存成否を同じ結果へ追加しない。`save_game()` の成功 / 失敗は別経路で扱う。
- `save_game()` は `bool` を返し、実保存失敗や保存可能性検証の失敗時は `save_failed(message)` を発火して共通通知へ伝える。slot削除後など意図的な保存抑止は `false` のみを返し、通知しない。
- 終了時保存に失敗した場合は即時終了せず、「再試行 / 保存せず終了」を表示する。ここでの再試行は同じ操作の再実行ではなく、`save_game()` の再試行だけとする。
- 港からタイトルへ戻る操作は、保存成功時だけ遷移する。保存失敗時は港に留まり、共通の `save_failed` 通知を維持する。
- タイトル由来の設定画面を経由しただけではゲームプレイセッションを開始せず、終了時にphantom saveを作らない。港へ入った後の設定画面ではゲームプレイセッションを維持する。

#### この判断の理由

現行の共通通知と終了時再試行で、保存失敗をプレイヤーへ伝え、明示的な保存リトライへつなげられる。売却・EXP・消費を含む操作を一括rollbackしたり自動再実行したりすると、適用回数の不整合や二重適用を招くため、v1.0の固定RCへ新しいトランザクション境界を持ち込まない。

`dirty` / `persisted` を追加する場合は、runtime状態を変更する全操作の戻り値、保存成功 / 失敗、slot削除・reset・移行・終了時再試行まで同じ意味で定義し、UIとfixtureを横断して固定する必要がある。これは現行コードに実装済みの契約ではないため、v1.0の文書・受入では実装済みとして扱わない。

#### 現行で保証すること

1. `save_game()` / `reset_game()` は成功 / 失敗を返し、実保存失敗や保存可能性検証の失敗を `save_failed(message)` へ伝える。意図的な保存抑止は `false` のみを返す。
2. 通常操作後の保存失敗は共通通知で伝わり、操作自体の成功表示と保存失敗通知を別経路で扱う。
3. 終了時保存が失敗した場合は即時終了せず、「再試行」または「保存せず終了」を選べる。
4. 港からタイトルへの戻りは保存成功時だけ実行し、失敗時の遷移を抑止する。
5. `dd70c322` の境界修正により、タイトル由来の設定経由でphantom saveを作らず、港由来の設定経由では終了時保存対象のセッションを維持する。

#### v1.0で保証しないこと

- 操作結果から「runtime変更が永続化済みか」を機械的に判別すること。現行コードに `dirty` / `persisted` 状態や結果fieldはない。
- 保存失敗時のruntime状態の自動rollback。失敗時に操作を取り消す契約はない。
- 保存失敗時の操作自動再実行。終了時の「再試行」は保存処理だけを再実行し、売却・EXP付与・消費などの操作を再適用しない。

#### ローンチ後へ送る条件

ローンチ後、LR-02のcodec / repository分離の前後で、次の条件を満たせる独立sliceとして再評価する。

1. 未保存状態の明示表示、操作単位の保存結果、または復旧導線が必要だという製品要件を確定する。
2. 全ての進行変更について、変更時のdirty化、保存成功時の解消、保存失敗時の保持、reset・slot削除・移行・slot切替の扱いを一つの契約として定義する。
3. 後方互換な `persisted` 結果fieldまたは共通helperのAPIを設計し、操作の自動再実行や二重適用を起こさない境界を決める。
4. 保存失敗fixtureで「runtime変更は1回だけ」「失敗後もdirty」「明示的な後続save成功で解消」「次回round-trip一致」を固定し、既存のsave smokeと同時に検証する。

上記条件が揃うまでは、v1.0の共通通知・終了時再試行・港の遷移抑止を維持し、`dirty` / `persisted` を実装済みとは記載しない。

### LR-02: `PlayerProgress` のschema / repository分離

優先度: **ローンチ後の最初の構造スライス**

`player_progress.gd` は1,700行超で、save fieldが宣言、reset、encode、validation、applyの複数箇所へ分散している。次の2段階だけを許可する。

1. pure `PlayerSaveCodecV1`: defaults、known keys、encode、validate、decodeを抽出する。全field round-tripと正常疎save / 破損fixtureを先に追加する。
2. `SaveRepository`: main / backup候補選択と原子的I/Oを抽出する。`PlayerProgress` の公開API、signal、autoload名は維持する。

namespace移行は既に独立しているため、この分割と同時に再設計しない。

### LR-03: 乱数streamのdomain分離

優先度: **E8 / E9着手前**

`GameData` の単一RNGを天候、依頼、釣行イベント、魚抽選、サイズ抽選が共有している。あるdomainの乱数呼出追加が別domainの再現系列を変える。カタログfaçadeは維持し、Quest / Encounter / TripEventへRNG注入またはdomain別streamを導入する。seed固定で各domainの独立性を検証する。

### LR-04: 二重起動時のsave競合

優先度: **P2調査**

namespace migratorはlockを持つが、通常のslot save / deleteはプロセス間lockを持たず共通tmp名を使う。初回販売はmacOSのシングルプレイヤーであり通常利用の再現は未確認だが、二重起動ではlost updateの可能性がある。先に2プロセスbarrier fixtureで再現性を確認し、必要ならslot単位lockまたは世代hash競合検知を追加する。

### LR-05: release meta-testの一括入口

優先度: **固定RC前／remediation・self-test確認済み**

`c6eb9130` で、`release_verify` 本体のself-test、E11 probe harness、settings isolation self-testを通常のrelease verify本体の前段へ固定順で各1回直列接続した。どれかが失敗した場合は本体へ進まず、preflight前後のsource／manifest安定性を確認する。`ec1157b6` で、exit codeだけでなく未説明ERROR/WARNINGもpreflight失敗とし、timeoutや割り込み時はprocess-groupをTERM→KILLで回収する。runner自身のSIGTERM時も子process groupを回収し、初回TERM送信を含むcleanupをBaseException保護内で実行する。`ba6050b9`で外側`TSURI_EXPORT_ARTIFACT_LOG`／`TSURI_EXPORT_VERIFY_LOG`をpreflight子processとself-test内部fixtureから隔離した。通常／bogus／既存形式poisoned env self-testはgreen、ただし固定RCの全runner実行と最終配布物verifyは未完である。

### LR-06: QA shell runtimeの共通化

優先度: **P2保守性**

Godot解決とHOME隔離が多数のshell wrapperに重複し、`GODOT_BIN` 対応や安全強度がばらつく。`tools/lib/qa_runtime.sh` へ解決・隔離だけを抽出し、画面固有capture手順は各wrapperへ残す。macOS実画面capture依存の処理はheadless helperへ混ぜない。

### LR-07: BGM playerの二重実装

優先度: **P2保守性**

`Main` のapp BGMと `ScreenBase` のpreview fallback BGMは、load、MP3 loop、player生成、終了処理が重複する。preview単体起動を維持する必要があるためfallback自体は削除せず、E11完了後にlooping player生成のpure helperだけを共有する。

### LR-08: pause所有権の調停

優先度: **pause menu / modal pause導入前の必須Gate**

現行runtimeで `SceneTree.paused` を操作するのは `Juicer` のhit stopだけであり、今回の修正で「既にpauseされている状態を解除しない」「重複hit stopは最長期限まで保持する」契約をsmokeへ固定した。ただしboolean 1つでは、hit stop開始後に別systemがpauseを要求した所有権を区別できない。現時点では第二のpause利用者がなくproduction退行経路はないため、RCへ未使用の大規模arbiterは入れない。

pause menu、modal pause、cutscene pauseのいずれかを追加する前に、token / reason-count型のpause arbiterを導入する。各requesterは自分のtokenだけをreleaseし、全token消滅時だけ `SceneTree.paused = false` に戻す。Juicerと新requesterの取得順を入れ替えたsmokeを同じコミットへ含める。

## 5. 実施順

### 固定RC前

1. E11の実装側（INPUT-COMMON → EXTERIOR → U-04 → 最小export回帰）は完了済み。Pre-RCの最終文書・外部証拠・最終受入を完了する。
2. LR-01のv1.0仕様判断は完了済みで、Gate充足済みとする。現行の共通通知＋操作成功と保存失敗の別経路＋終了時再試行＋港の保存失敗時遷移抑止をRC入力として扱い、`dirty` / `persisted` 契約は追加しない。
3. LR-05のrelease preflight／process-group回収は`c6eb9130`で1コマンドへ接続し、`ec1157b6`で未説明ERROR/WARNING拒否とrunner自身SIGTERM時の回収を、`ba6050b9`で成果物env隔離をremediation済み。negative/interrupt fixtureと通常／bogus／既存形式poisoned envを含むself-test exit 0を確認済み。成果物env付きskeleton verifierはgreenだが`--rc`ではない。
4. clean worktreeから固定RCを作り、release verifier、性能 / soak、3難易度通し確認を行う。

### ローンチ直後

1. LR-02をcodec、repositoryの順に実施する。
2. LR-02の前後で、LR-01のdirty / persisted契約を独立sliceとして再評価する。§4の条件が揃わない限り実装しない。
3. LR-04の二重起動fixtureで必要性を確定する。
4. LR-06、LR-07を独立コミットで進める。

### pause機能追加前

1. LR-08のpause arbiterを導入し、Juicerと第二requesterの所有権を順序違いで検証する。

### E8 / E9前

1. LR-03のdomain別RNGを導入する。
2. 新魚・新エリア追加時にsave field round-trip、素材所有、release discoveryを同じGateで確認する。

## 6. 不変条件

- `PlayerProgress` のautoload名、公開API、signalを破壊しない。
- save field追加はcodecのround-trip fixtureと同じコミットにする。
- UI共通化と画面upliftを同一コミットへ混ぜない。
- `docs/qa/*_qa.md` のfreeze値は、docs/19の再オープン条件なしに動かさない。
- visual QAは実captureを共通validatorへ通し、ファイル存在だけでgreenにしない。
- 大規模分割は「行数を減らすため」ではなく、テスト可能なpure境界が先に定義できた場合だけ行う。

## 7. 2026-07-28統合後の同期境界

指定された統合後実測は次のとおり全てexit 0だった。

| 対象 | 結果 | 事実 |
|---|---|---|
| title exterior asset check / self-test | pass | source→product処理、self-test、title name/version/icon/splash/namespace/runtimeを確認 |
| release verifier self-test | pass | `c6eb9130` のpreflight固定順、source／manifest安定性、process-group回収、atomic reportに加え、`ec1157b6` の未説明ERROR/WARNING拒否、runner自身SIGTERM、初回TERM送信のcleanup、`ba6050b9`の成果物env隔離を自己検証 |
| E11 QA harness | pass | 13画面finding 0、baseline再現性、strict負fixture、release tests=47 |
| settings isolation | pass | settings isolation self-test: ok |
| export launch regression | pass | macOS Universal debug/release `.app`、create/reload/migration、bundle manifest 11件、PCK hash一致、source commit `474b0f3e201d...`。`38d02325`のfresh macOS release manifest/PCKは旧icon source/import/CTEX 0、新icon marker、ICNS、debug/release `CFBundleShortVersionString`/`CFBundleVersion`=1.0.0を確認 |
| E11 U-04同一状態QA | pass | `38d02325`（worker source=`a740a25b`）で`7d3f159e`基準の8状態before/afterを決定的mtimeで再capture。3slot/occupiedの現行UI・slot内容・表示時刻一致、boot通常run／明示publisherのatomic persist、並列fixtureを確認 |
| remediation review / targeted QA | pass | 独立review P0〜P3 0。save、title input、main navigation、targeted QA、validate、export green。初回Godot signal11 runは不採用、別fresh rootの成功runだけを採用 |
| `git diff --check` | pass | exit 0 |

### LR-05成果物env remediationの追補実測

- 初回統合後attempt `a078bb14` はfresh export自体はPASSしたが、成果物env付きskeleton verifierがpreflight 1本目で停止した。外側`TSURI_EXPORT_ARTIFACT_LOG`／`TSURI_EXPORT_VERIFY_LOG`の内部fixture漏洩によるsource衝突と`KeyError: tests`を確認し、`/private/tmp/tsuri_release_verify_final_a078bb14_20260728_0100/release_verify_report.json`（status=failed、source/manifest stable）はPASS根拠に採用しない
- `d6d2b771`（worker）→`ba6050b9`（main）で、outer本体は成果物envを消費したままpreflight子processから2変数を除去し、self-test直接起動時も内部fixtureへ漏らさない。fresh export `/private/tmp/tsuri_quest_umi_export_envfix_ba6050b9_20260728_0130` はsource tree `c6581fcaca9a1017a4f4bf3a30f94e34aaeef0ef`、release pack 1003、PCK hash `777a4b8f0c3084dd265c7041dddb140ce75798675435186952445ee283b7b15f`一致、artifact contract pass
- 成果物env付きskeleton verifier `/private/tmp/tsuri_release_verify_envfix_ba6050b9_20260728_0130/release_verify_report.json` は`skeleton_passed`。preflight 3本全pass、validation pass、discovery 47、passed 45／covered_by_save_system_verify 1／pending_rc_evidence 1、export_evidence=consumed、source/manifest stable、未説明ERROR/WARNING 0、残留process 0。`--rc`ではなく、固定RC full verify、署名／公証／最終hash、RIGHTS-01B、性能/soak、9セル、最終ZIP、Pre-RC／RC／Launch Gate／releaseは未完

この同期は、`0fcba1d5` のLR-01 v1.0保存結果契約、`c6eb9130` のLR-05、`474b0f3e` のE11外装/U-04、および`ec1157b6`／`38d02325`／`ba6050b9`の段階的remediationを実測可能な範囲で台帳へ反映するためのもの。Pre-RC、RIGHTS-01AのU-01/U-02/U-03/U-05/U-06/U-08、RIGHTS-01B/U-07、TARGET-01、Apple Developer Program加入・証明書・署名・公証・staple、固定RC全verify、性能/soak、9セル、DOCS-RELEASE最終close、itch.io配布は未完のまま管理する。
