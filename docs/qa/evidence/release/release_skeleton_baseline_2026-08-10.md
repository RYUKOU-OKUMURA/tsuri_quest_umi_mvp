# Release skeleton 48対象 baseline（2026-08-10）

## 結論

cleanな `main` に対するskeleton modeは正式実行で合格した。

- source commit: `2e524369627f154d4a8dad40e77db51f7034b48f`
- source tree: `939db0e1f2e772782464e7c93f60e09e039f2e5f`
- Godot: `4.7.stable.official.5b4e0cb0f`
- manifest SHA-256: `607ed372b0a2b3dc89a2bf286e837e2e76df14e791b887bab80f32368342fe51`
- report SHA-256: `4f3a44505e26e903cf568b2e5ba899622a47c1068d29eda5d7972d607ebe725f`
- report: `/private/tmp/tsuri_release_baseline_48_20260810_unsandboxed/release_verify_report.json`

## 再現コマンド

```zsh
./tools/release_verify.sh \
  --output-dir /tmp/tsuri_release_baseline_48_20260810_unsandboxed

shasum -a 256 \
  /tmp/tsuri_release_baseline_48_20260810_unsandboxed/release_verify_report.json
```

macOSのsystem CA取得を許可された通常のローカル実行環境で実行する。source root外の出力先を使い、開始から終了までworktreeを変更しない。

## 結果

| 項目 | 結果 |
|---|---|
| status / mode | `skeleton_passed` / `skeleton` |
| discovery | 48 |
| runner内訳 | direct_scene 43 / save_system 2 / direct_script 1 / export_evidence 1 / settings_smoke 1 |
| status内訳 | passed 46 / covered_by_save_system_verify 1 / pending_rc_evidence 1 |
| preflight | release self-test / E11 harness / settings isolation の3本すべてpass |
| validation | pass |
| source | commit / tree / dirty digestが開始終了で一致、stable |
| manifest | 開始終了SHA-256一致、stable |
| ERROR / WARNING | 未説明0。negative fixture由来を含む既知WARNING 88件はscope内 |

`pending_rc_evidence 1` は `export_launch_smoke.tscn` であり、skeleton modeでは意図した状態である。この合格は固定RC、署名・公証、最終成果物hash、RIGHTS-01B、性能/soak、3難易度9セル受入を代替しない。

## 不採用attempt

先にmanaged sandbox内で次を実行した。

```zsh
./tools/release_verify.sh \
  --output-dir /tmp/tsuri_release_baseline_48_20260810
```

reportは `/private/tmp/tsuri_release_baseline_48_20260810/release_verify_report.json`。release self-testはpassしたが、E11 preflightの各Godot起動でmacOS system CA取得が拒否され、次のエラーを10件検出してfail-closeした。

```text
ERROR: Condition "ret != noErr" is true. Returning: ""
```

E11 wrapperのexit code自体は0でも、release verifierが未説明ERRORを拒否し、本体へ進まなかった挙動は契約どおりである。ただしこれはmanaged sandbox固有のホスト制約であり、製品回帰の証拠には採用しない。不採用reportはpreflight停止のためsource commit / treeが記録されておらず、機械的に確認できるのはpreflight時のmanifest SHA-256一致までである。前節に記録したclean commit / treeを制限外環境で完走した結果だけを正式baselineとする。
