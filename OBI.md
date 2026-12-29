# OBI and Gowin JTAG / 接続ガイド

The OBI wrapper, the Gowin JTAG bridge and the required PULP sources are
included. Build the [standalone test](README.md) and run
`ctest --test-dir build -V -R '^obi-smoke$'` to exercise the interface.

## OBI integration / 接続仕様

- [LM_obi_wrapper](src/LM_obi_wrapper.sv) と [obi_cut](src/obi_cut.sv) を接続します。
  [OBI型定義](src/obi_pkg.sv) の `req && gnt` で受理します。各ターゲットは読み書きともに
  受理の**次のクロック以降**に `rvalid` を受理順に1回ずつ返してください。
  受理と同じクロックに返せるのは、それより前に受理した要求への応答だけです。
- テストベンチのSRAMは `0x20000000` 起点の64 KiBです。RV32IM、M/Uモード、
  PMAと精密なメモリアクセスを有効にし、A、B、Zicondは無効にします。
  [最小テストベンチ](tb/tb_obi_smoke.sv)で接続例を確認できます。
- [合成用リスト](filelists/lm_obi_debug.f) のパスは配布ルート基準です。
  インクルード先は `src` と `vendor/pulp-platform/common_cells/include` です。
  メモリマップには [lm_fpga_region_pkg](target/fpga_common/rtl_top/lm_fpga_region_pkg.sv)
  を追加します。合成用の `rvdasm_synth.sv` とシミュレーション用の `rvdasm.sv` は
  同名のモジュールを定義するため、同時に指定しません。
- [互換リスト](target/tangprimer25k/rtl.f) はリストの所在を基準にした相対パス版です。
  新規の統合では配布ルート基準の一覧を使用してください。
- Goma LMのCMakeテスト `obi-smoke` はGowinのUSER2端子を模擬します。
  命令フェッチとSBA書き込みを保留した状態でJTAGからリセットを要求し、
  応答がすべて戻ってからリセットされ、SRAMの先頭から再起動することを検証します。
  リセット中にSBAのバイト書き込みを発行し、許可待ちの間に `dmactive` を解除しても、
  元のアドレスの指定バイトだけが一度更新され、応答が一度だけ戻ることも確認します。
  RTLのアサーションを有効にしてデバッグ無効時の応答とhartinfoも確認します。
  乗算結果をSRAMに書いて読み戻し、`0x10000020` への通知を監視します。
  実機での動作は接続先のボードで確認してください。

## Gowin JTAG

Gowin版は `GW_JTAG` のUSERチェーンを使います。`jtag_trst_n` はHighに固定します。
外部TCK/TMS/TDI入力は無視され、TDO出力は常にLowです。

### デバッガからのレジスタアクセス

レジスタ番号の自動増分（`aarpostincrement`）には対応していません。
指定した場合は読み書きも `postexec` も実行せず、`abstractcs.cmderr` に 2 を返します。
`cmderr` が 0 以外の間、`command` への書き込みは無視されます。
`data` と `progbuf` は引き続き読み書きできますが、コマンドは自動実行されません。
`abstractcs.busy=0` を確認して `abstractcs` に `0x700` を書き、エラーをクリアしてから
レジスタ番号を明示してアクセスしてください。

### デバッガからのリセット

ラッパーはOBI転送の完了を待ってCPUとバスをリセットし、その間もDMとDTMは動作します。
DM は CPU がリセットを受ける最初のクロックで `havereset` を記録します。
新しいリセットを確認するには、要求前に `ackhavereset` で以前の記録を消してください。
`ndmreset_o` は周辺回路向けです。ラッパーの `rst` に戻すとデバッグ接続が切れます。
外部の OBI cut は周辺回路と同じタイミングでリセットしてください。
CPU の再開時に先頭のフェッチを受け取れるよう、リセットを遅延させないでください。

## Third-party notices / 個別ライセンス

[Goma LM](LICENSE) uses Apache-2.0 for its original sources unless noted otherwise.
Third-party code retains its own headers and terms. The included PULP files
are unmodified excerpts from the revisions recorded in [PULP_REVISIONS](PULP_REVISIONS).

- [pulp-platform/riscv-dbg](https://github.com/pulp-platform/riscv-dbg) · [LICENSE](vendor/pulp-platform/riscv-dbg/LICENSE) · [LICENSE.SiFive](vendor/pulp-platform/riscv-dbg/LICENSE.SiFive)
- [pulp-platform/common_cells](https://github.com/pulp-platform/common_cells) · [LICENSE](vendor/pulp-platform/common_cells/LICENSE) · [Apache-2.0](LICENSE) for files so marked
- [Gowin JTAG bridge](target/fpga_common/jtag/) · [MIT](target/fpga_common/jtag/LICENSE)
