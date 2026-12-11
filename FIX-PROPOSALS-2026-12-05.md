# Kotsubu RMK 修正案（2026-12-05）

REVIEW-2026-12-05.md の指摘に対する具体的な修正案。コードは未変更（本書は提案）。
項目6は仕様調査済み。項目11は実機確認事項としてユーザー担当。

---

## 1. ディープスリープ到達性（matrix.rs / power.rs）

**変更A（本命）**: `power::deep_sleep_wait_secs()` から sleep-state ゲートを外す。
`DEEP_SLEEP_REQUIRES_SLEEP_STATE` の判定は `should_enter_deep_sleep()` 側に残っているので、
待ち時間の計算から外してもポリシーは変わらない（System OFF への遷移可否は最終判定で効く）。

```rust
// power.rs: deep_sleep_wait_secs() から以下を削除
- if unified_policy::DEEP_SLEEP_REQUIRES_SLEEP_STATE &&!is_sleeping() {
- return None;
-}
```

これで放置時の流れが成立する: idle 0 で wait_for_key が 1800 秒タイマー付きで待ちに入る
→ 300 秒で sleep_manager が SLEEPING=true → 1800 秒でタイマー満了
→ ループ先頭で should_enter_deep_sleep() が true → System OFF。

**変更B（保険）**: `wait_for_key()` の `None` 分岐（USB configured 時など）にも再評価の上限を設ける。
現状は select4 の無期限待ちで、USB を抜いてもマトリクスが気づけない。

```rust
// matrix.rs: None 分岐を select5 化し、60秒ごとに再評価へ戻す
None => {
let [row0, row1, row2, row3] = &mut self.rows;
match select5(
row0.wait_for_high(),
row1.wait_for_high(),
row2.wait_for_high(),
row3.wait_for_high(),
Timer::after_secs(60),
)
.await
{
Either5::Fifth(_) => WaitForKeyResult::DeepSleepDeadlineReached, // ループで再評価
_ => WaitForKeyResult::KeyPressed,
}
}
```

**変更C（保険）**: `wait_for_key()` が KeyPressed で戻る際に `power::note_activity()` を呼ぶ。
デバウンスに乗らなかった起床（グリッチ等）でも idle がリセットされ、
「起床直後に System OFF へ逆戻り」を防ぐ。stay_awake_until の設定と併せて1行追加するだけ。

- 効果: 放置で確実に System OFF へ到達。リスク: 低（遷移可否の最終判定は不変）。
- 実機確認: 打鍵停止 → 300秒でスリープ（LED消灯）→ 1800秒で System OFF（復帰時にリセット理由ログ "Woke from System OFF" が出ること）。

## 2. ストレージ領域の予約（memory.x）

FLASH の LENGTH をストレージ開始アドレスまでに制限し、育ちすぎたらリンクエラーにする。

```
- FLASH: ORIGIN = 0x00001000, LENGTH = 1020K
+ /* LENGTH ends at board_config::STORAGE_START_ADDR (0xA0000) so the linker
+ fails instead of overwriting the RMK storage region. */
+ FLASH: ORIGIN = 0x00001000, LENGTH = 0x9F000
```

- 効果: サイレントな設定破壊をビルドエラーに変換。リスク: なし（現行バイナリは十分小さい）。
- 補足: STORAGE_START_ADDR を変えるときはここの LENGTH も追随が必要。その旨を board_config.rs 側にもコメントを1行足すとよい。

## 3. build.rs の検証発火とエラー明確化（build.rs）

**変更A**: main() に再実行トリガーを追加。

```rust
println!("cargo:rerun-if-changed=keyboard.toml");
println!("cargo:rerun-if-changed=Cargo.toml");
println!("cargo:rerun-if-changed=src/unified_policy.rs");
```

**変更B**: vial.json 不在・不正時の panic を分かりやすく。

```rust
Err(_) => panic!("vial.json is required but could not be opened"),
...
let parsed = json::parse(&content).expect("vial.json is not valid JSON");
```

- 任意の第2段: 手書き TOML パーサを `toml` クレート（build-dependencies）に置換。効果はあるが変更量が増えるので、まずは A+B の最小修正を推奨。

## 4. バッテリー残量（main.rs / led_widget.rs / unified_policy.rs）

**変更A（バグ修正）**: 負値クランプ。

```rust
// main.rs battery_manager
-let percent = battery_percent_from_adc(sample_buf[0] as u16);
+let percent = battery_percent_from_adc(sample_buf[0].max(0) as u16);
```

**変更B（精度）**: 線形補間を LiPo 放電曲線の簡易 LUT に置換（軽負荷時の代表値、実測で調整前提）。

```rust
// (mV, %) の折れ点。区間内は線形補間。
const BATTERY_CURVE: [(u32, u32); 8] = [
(3300, 0), (3600, 10), (3700, 25), (3800, 50),
(3900, 70), (4000, 85), (4100, 95), (4200, 100),
];
```

**変更C（ちらつき対策）**: サンプリングを4回平均にし、critical 判定にヒステリシスを持たせる
（入る: <20%、抜ける: >=23%）。ヒステリシスは led_widget 側の `is_battery_critical` 呼び出しを
状態持ちに変えるか、unified_policy に enter/clear 2つの閾値定数を置く。

**変更D（任意）**: 充電状態の取得。XIAO nRF52840 は充電ステータスが P0.17（CHG、充電中 Low）に出ているはずなので、
Input で読めば `ChargeState::Charging / NotCharging` を出せる。※ピン割り当ては Seeed のピンマップで要確認。

## 5. 低バッテリーLEDの競合（led_widget.rs）

`BatChange` の3番目の分岐（critical 継続中の再アーム）を削除し、固体赤表示は critical 入りの初回だけにする。

```rust
} else if!critical && bat_critical {
bat_critical = false;
-} else if critical {
- show_temp_color(... LED_RED...); // ← 削除
}
```

以降は bat_critical の点滅分岐がそのまま働く。

## 6. LFCLK を水晶（XTAL）に変更（main.rs）

**調査結果**: XIAO nRF52840 には基板側に 32.768kHz 水晶が実装されている（P0.00/P0.01 = XL1/XL2）。
- Seeed 公式の Adafruit nRF52 コア variant.h が `#define USE_LFXO // Board uses 32khz crystal for LF` と明記。
- 回路図ベースの Rust BSP でも「32.768 kHz fitted（回路図の DNP 表記は古い）」と確認されている。
- なお Raytac MDBT50Q モジュール自体は 32MHz 水晶のみ内蔵で、32.768kHz はモジュール外（= XIAO 基板側）実装。
- 本ファームウェアのピン割り当てで P0.00/P0.01 は未使用（行列・SPI・LED・ADC とも重ならない）ことも確認済み。

**変更**: lfclk_cfg を XTAL に。

```rust
let lfclk_cfg = mpsl::raw::mpsl_clock_lfclk_cfg_t {
- source: mpsl::raw::MPSL_CLOCK_LF_SRC_RC as u8,
+ source: mpsl::raw::MPSL_CLOCK_LF_SRC_XTAL as u8,
rc_ctiv: mpsl::raw::MPSL_RECOMMENDED_RC_CTIV as u8, // XTAL時は未使用
rc_temp_ctiv: mpsl::raw::MPSL_RECOMMENDED_RC_TEMP_CTIV as u8, // XTAL時は未使用
- accuracy_ppm: mpsl::raw::MPSL_DEFAULT_CLOCK_ACCURACY_PPM as u16,
+ accuracy_ppm: 20, // 一般的な 32.768kHz 水晶の精度
- skip_wait_lfclk_started: mpsl::raw::MPSL_DEFAULT_SKIP_WAIT_LFCLK_STARTED!= 0,
+ skip_wait_lfclk_started: false, // 水晶の発振開始を待つ
};
```

- 効果: LFRC の定期キャリブレーション（HFCLK 起動）が不要になり待機電流が下がる。BLE のタイミング精度も上がる。
- リスク: もし水晶が無ければ MPSL がクロック開始で止まる。初回書き込み時は現行ビルドの UF2 を手元に残し、起動（USB認識/LED自检）を確認すること。問題があれば RC に戻す。

## 7. USB_CONFIGURED の初期取りこぼし（power.rs）

実害の可能性は低いと判断（USB の configured はホスト主導で、購読開始後に必ず遷移イベントが来る）。
今回は変更せず経過観察。将来 deep sleep 誤遷移が疑われたら、起動時に RMK の現在状態を引く方法を検討。

## 8. dev プロファイルの panic（Cargo.toml）

```toml
[profile.dev]
-panic = "unwind"
+panic = "abort"
```

（行ごと削除でも可。thumbv7em のデフォルトは abort。）

## 9. スキャンのタイミング（matrix.rs）

現状で実害なし（tick 32.768kHz のためセトリング待ちの実効は約30µs）。触らない。
将来スキャン遅延や消費電力を詰めたくなったら、セトリング待ちを Timer から
`cortex_m::asm::delay` のビジーウェイトに替えるのが候補。

## 10. 定数の一元化と Watch 枠（keymap.rs / matrix.rs / power.rs）

- 行列寸法を board_config.rs に集約し、keymap.rs と matrix.rs の両方が参照する。
```rust
// board_config.rs
pub const MATRIX_ROWS: usize = 4;
pub const MATRIX_COLS: usize = 10;
// keymap.rs: pub const ROW: usize = crate::board_config::MATRIX_ROWS; 等
// matrix.rs: const ROW_COUNT: usize = crate::board_config::MATRIX_ROWS; 等
```
- `ACTIVITY_WATCH` の容量を 2 → 4 に上げ、将来の receiver 追加で panic しない余裕を持たせる（RAM 数バイト増のみ）。

## 11. ディープスリープ復帰（matrix.rs）

書き込み後に「System OFF → col8/col9（P0_02/P0_03 の直接列）のキーで復帰できるか」を確認。
もし復帰できない場合は保険として、`configure_row_wakeup()` と同様に直接列ピンも PAC で
出力 High に明示設定してから System OFF に入る変更を追加する。
（74HC595 側の列は VDD が生きている限り出力保持されるので、問題が出るとすれば直接列側。）

---

## 実装の進め方（提案）

- まとめて1回で入れるなら: 1（A+B+C）・2・3（A+B）・4（A）・5・8・10 は低リスクで相互干渉なし。
- 4（B/C/D）と 6 は挙動が変わるので、別コミットにして実機で様子見が安全。
- 実装は従来どおり OpenCode で行い、ビルド確認まで。書き込みと実機確認はユーザー。

---

## 実施結果（2026-12-05 追記）

- フェーズ1（低リスク一括：項目1・2・3・5・7・8＋定数一元化）: 実装・ビルド・書き込み完了、実機で入力正常を確認。
- フェーズ2（項目4B LUT・4C 平均化＋ヒステリシス）: 実装・ビルド・書き込み完了。
- **項目6（XTAL化）は中止**: 書き込んだところ MPSL が起動時に LFCLK 待ちでハングし全機能停止（ブートローダーからフェーズ1 UF2 で復旧）。この個体では 32.768kHz 水晶が発振開始しない（モジュールリビジョンにより未実装の可能性）。lfclk_cfg は RC のまま、理由を main.rs にコメント済み。再試行しないこと。
- 項目11（System OFF からの col8/col9 復帰）: 未検証（1800秒放置テスト待ち）。
