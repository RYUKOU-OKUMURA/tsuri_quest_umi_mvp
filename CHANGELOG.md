# Changelog

このファイルは製品向けの変更概要です。詳細な実装履歴と進行状態の正本は `docs/30_v2_expansion_overview.md` §6・§7です。

## [1.0.0] - 未リリース

Pre-RC開発中。SAVE-04、E7難易度、E11の設定・削除・表示・共通入力・13画面の画面別入力（finding 0）、release verifier骨格は完了しています。E11の残りは製品外装（EXTERIOR）と最終受入です。権利・対象Mac・Apple Developer Program加入・証明書発行・署名/公証/stapleの外部実行証拠、固定RCでのRC mode実行、性能/soak、3難易度9セル受入が完了するまでリリース日と成果物hashは確定しません。

### 追加

- 9釣り場、3時間帯、通常・拡張魚80種、各地のヌシ8種
- レベル上限50と二段階成長曲線、食経験値、料理5種、食事効果
- 竿5種、仕掛け7種、船3種と段階的な釣り場解放
- 魚図鑑、称号31件、記録更新、依頼ボード、釣行イベント、海図断片
- 危険海域のサメ9種、横取り・餌魚選択、生簀でのサメ10種育成、メガロドン
- 3スロットセーブ、原子的書き込み、バックアップ復元、未知version guard、旧ユーザーデータ領域からの非破壊移行
- 旧saveの未知魚・サメ・ヌシ依頼を除去し、正常依頼を維持して3件へ補充するSAVE-04 repair
- 新規セーブ時の3難易度、難易度別の安全域・ライン切れ・魚スタミナ・売値・料理/サメ餌やりEXP調整、タイトル選択・上書き確認、ステータス表示
- macOS Universal向け最小export設定とexport起動smoke
- 47対象（46 tscn + script-only audit 1、direct_scene 42 / save_system 2 / direct_script 1 / export_evidence 1 / settings_smoke 1）の完全列挙、manifest完全一致、run固有HOME/ログ、source開始終了digest、未知ERROR/WARNING検査、RC証跡再hashを行うrelease verifier骨格

### 改善

- 1280×720向けの全画面UI、共通パレット・フォント・素材参照規約
- 港の司令盤、釣り場マップ、水中ファイト、料理、市場、図鑑、装備、生簀などの画面品質
- 魚素材の重複除去と素材契約監査
- プロジェクト全体検証に製品識別子・ライセンス文書監査を統合

### リリース前の残作業

- E11製品外装（EXTERIOR）・最終受入（設定・削除・表示・共通入力・13画面入力は実装済み）
- RIGHTS-01A/01B、対象Mac、Intel確認、Apple Developer Program加入・証明書発行・Developer ID署名・公証・stapleの外部実行証拠
- 固定RCでのrelease verifier RC mode実行・最終証跡、最終配布物manifest、性能・9セル受入

## [0.1.0] - 2026-06-23

- Godot 4.7用MVPプロジェクトを作成
- 水中釣りファイトと初期の限定的な魚カタログを実装
- 売却、料理、レベル、食事効果、竿購入、図鑑、JSONセーブを実装
- 初期要件・設計資料と企画用モックアップを追加
