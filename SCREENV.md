# Goma LM for ScreenV / ScreenV向けGoma LM

This package is self-contained. It includes OBI, the Gowin JTAG bridge and
the PULP sources needed by ScreenV. The ScreenV SoC and V9968 are separate.
No Goma LM submodule initialization is needed inside this package.

## ScreenVに組み込む

ScreenVの新しい作業コピーで、V9968をScreenV指定版に初期化し、
この配布物のルートを `external/LM` に配置します。
`external/LM/src/LM.sv` が見える階層にしてください。
既存のLMチェックアウトへの上書きは避けてください。
ScreenV側のサブモジュールが開発版を指す間は、差し替え後に
`make deps` やLMのサブモジュール更新を実行すると参照先が戻り得ます。

ScreenVのルートから以下を実行します。Ubuntu 24.04ではGoma LMの
[必要ツール](README.ja.md)に加えて `libpng-dev` と `patch` を使用します。

```sh
make lint
make test X11=0 JOBS=4 FRAMES=24
make compare X11=0 JOBS=4 WAIT_MODE=wfi FRAMES=3
make -f fpga/console138k/board.mk board-test X11=0 JOBS=4 HDMI_FRAMES=2
```

Tang Console 138K Cの配置配線には対応するGowin EDAの `gw_sh` を指定します。

```sh
make -f fpga/console138k/board.mk board JTAG=1 GW_SH=/opt/gowin_edu/IDE/bin/gw_sh \
    PLACE_OPTION=3 ROUTE_OPTION=1 REPLICATE_RESOURCES=1
```

このコマンドは合成と配置配線、タイミングチェックを行います。実機には書き込みません。
以下はOBIとJTAGの修正前の参考値です。ScreenV `7dcbcd68`、clip、
Gowin Education V1.9.11.03で、上記の配置配線設定では
最小Setup余裕が0.150 ns、最小Hold余裕が0.144 nsでした。ScreenVのJTAG有効時の
既定設定（2 / 2 / 1）では同じネットリストと制約で映像系にSetup違反が10件あり、
最小余裕は−0.742 nsでした。ビルドごとに `check_board.py` の合否を確認してください。
汎用配線を使う `clk_d` の警告PR1014が残ります。実機での映像とJTAG通信は未確認です。

JTAG接続時はScreenV側の `fpga/console138k/openocd.cfg` を使います。
この設定がGoma LM側の共通設定を読み込み、138K用のIDCODEを指定します。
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
ScreenV `7dcbcd68` の `screenv_probe.sv` でJTAGを使う場合は、ラッパーの
`.rst(cpu_rst)` を `.rst(rst || loading)` に変更してください。
外部OBI cutには遅延させずに `rst || loading || (DEBUG && ndmreset)` を入力し、
CPUの再開時に先頭のフェッチを受け取れるようにします。

## OBI integration / 接続仕様

- [LM_obi_wrapper](src/LM_obi_wrapper.sv) と [obi_cut](src/obi_cut.sv) を接続します。
  [OBI型定義](src/obi_pkg.sv) の `req && gnt` で受理します。各ターゲットは読み書きともに
  受理の**次のクロック以降**に `rvalid` を受理順に1回ずつ返してください。
  受理と同じクロックに返せるのは、それより前に受理した要求への応答だけです。
- ScreenVのSRAMは `0x20000000` 起点の64 KiBです。RV32IM、M/Uモード、
  PMAと精密なメモリアクセスを有効にし、A、B、Zicondは無効にします。
  [最小テストベンチ](tb/tb_screenv_obi.sv)で接続例を確認できます。
- [合成用リスト](filelists/lm_obi_debug.f) のパスは配布ルート基準です。
  インクルード先は `src` と `vendor/pulp-platform/common_cells/include` です。
  メモリマップには [lm_fpga_region_pkg](target/fpga_common/rtl_top/lm_fpga_region_pkg.sv)
  を追加します。合成用の `rvdasm_synth.sv` とシミュレーション用の `rvdasm.sv` は
  同名のモジュールを定義するため、同時に指定しません。
- [互換リスト](target/tangprimer25k/rtl.f)はScreenVの `probe.tcl` が読む相対パス版です。
  Tang Primer 25Kのボード一式は含みません。
- Goma LMのCMakeテスト `screenv-obi` はGowinのUSER2端子を模擬します。
  命令フェッチとSBA書き込みを保留した状態でJTAGからリセットを要求し、
  応答がすべて戻ってからリセットされ、SRAMの先頭から再起動することを検証します。
  リセット中にSBAのバイト書き込みを発行し、許可待ちの間に `dmactive` を解除しても、
  元のアドレスの指定バイトだけが一度更新され、応答が一度だけ戻ることも確認します。
  RTLのアサーションを有効にしてデバッグ無効時の応答とhartinfoも確認します。
  乗算結果をSRAMに書いて読み戻し、`0x10000020` への通知を監視します。
  実機JTAG通信や映像出力は別途ScreenV側で確認します。

## Third-party notices / 個別ライセンス

[Goma LM](LICENSE) uses Apache-2.0 for its original sources unless noted otherwise.
Third-party code retains its own headers and terms. The included PULP files
are unmodified excerpts from the revisions recorded in [PULP_REVISIONS](PULP_REVISIONS).

- [pulp-platform/riscv-dbg](https://github.com/pulp-platform/riscv-dbg) · [LICENSE](vendor/pulp-platform/riscv-dbg/LICENSE) · [LICENSE.SiFive](vendor/pulp-platform/riscv-dbg/LICENSE.SiFive)
- [pulp-platform/common_cells](https://github.com/pulp-platform/common_cells) · [LICENSE](vendor/pulp-platform/common_cells/LICENSE) · [Apache-2.0](LICENSE) for files so marked
- [Gowin JTAG bridge](target/fpga_common/jtag/) · [MIT](target/fpga_common/jtag/LICENSE)
