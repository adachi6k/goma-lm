# Goma LM — 32ビットRISC-Vコア

<p align="center">
  <img src="assets/goma-lm.png" alt="Goma LM" width="382">
</p>

[English](README.md) · 日本語

Goma LMは、SystemVerilogで記述した5段インオーダーのRV32IMコアです。
この配布版には[コア本体](src/LM.sv)、[AXI4-Liteラッパー](src/LM_axi_wrapper.sv)、
Verilator用のシミュレータと [LM Small](target/small/README.md)（RV32I_Zmmul、2R1W）を収録しています。
[Small DSP](target/small/dsp.md) は、Zba・Zicond、Zilx草案0.9のRV32添字付きロード全8種、
P草案0.61からPACKを含む5命令を選べる構成です。
次のパッケージを導入すれば、
Git、サブモジュール、ネットワーク接続、FPGA開発ツールは不要です。

Goma（ごま）はプロセッサファミリー名、LMはこのコアのグレード名です。
RTLのモジュール名は `LM` です。

[AXI4-Lite とコアの接続ガイド](INTEGRATION.md) に配線例、合成用ファイル一覧、構成別の検証範囲をまとめています。

[ELFの命令要件と互換性検査](ELF.md)

## Ubuntu 24.04でビルドしてテストする

```sh
sudo apt-get update
sudo apt-get install build-essential cmake ninja-build verilator python3 \
  zlib1g-dev liblz4-dev gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf
cmake -S . -B build -G Ninja
cmake --build build -j 4
ctest --test-dir build --no-tests=error --output-on-failure -j 4
```

ビルド時に[基本テスト](tests/custom/)と[乗除算テスト](target/small/zmmul.S)をアセンブルします。
加算、前方分岐、ストアとロードのバイト位置、`mconfigptr` CSR、LR/SC、アトミックメモリ操作を
両方のモデルで確認します。乗算結果の転送タイミングはDirectで確認します。
DirectとAXIで乗除算を、AXIのZmmul構成でDIV・REM系の違法命令例外を検査します。
固定1サイクルSRAM用の `lm-small`、`lm-small-dsp` と OBI 接続の `obi-smoke` を含む **21件** を実行します。
[OBI と Gowin JTAG の接続ガイド](OBI.md) に合成用ファイル一覧と接続条件をまとめています。

| モデル | 実行ファイル | テストベンチ |
| --- | --- | --- |
| Direct（1サイクル応答） | `build/simx_direct` | [tb_LM_direct](tb/tb_LM_direct.sv) |
| AXI4-Lite（シングルマスター） | `build/simx` | [tb_LM](tb/tb_LM.sv) |
| AXI4-Lite（Zmmul、除算なし） | `build/simx_axi_zmmul` | [tb_LM](tb/tb_LM.sv) |

各実行ファイルは引数を省略すると実行ファイルと同じ場所の `lm-add-smoke.hex` を実行します。
実行ファイルを移動するときは、このファイルも一緒に移動してください。
個別の実行例を示します。

```sh
./build/simx_direct
./build/simx -q build/rv32m.hex
./build/simx_axi_zmmul -q build/rv32i-zmmul.hex
ctest --test-dir build -V -R '^lm-small$'
```

32ビットのAXI4-LiteラッパーではAWREADYとWREADYを独立に制御できます。
接続先はAW先行、W先行、同時のいずれでも受理でき、両方を受理した後にB応答を1回返します。
未完了の書き込みは最大1件です。`axi-split-rv32ua-p-amo` で両順序と待ちを検証します。

両テストベンチでRV32Aを有効にしています。AXIラッパー単体では既定で無効です。
有効にする場合は、アトミック操作の対象領域にアクセスするマスターが1つであることを保証し、
`ASSUME_SINGLE_MASTER_ATOMIC_REGION=1` を指定してください。
テストはMモード、Sv32とL1キャッシュ無効で実行します。
FPGAボード用プロジェクトとLinuxイメージは別管理です。

### AXI4-Lite のバス幅

アドレスとデータは各32ビット、書き込みストローブは4ビット固定です。
接続の互換性のために残す `AXI_AW` と `AXI_DW` は両方とも32を指定します。
32以外ではシミュレーションを停止します。Gowin 合成では `$fatal` が無視されることが
あるため、合成前に配布物のルートで実際の接続と同じ幅を指定して検査してください。

```sh
verilator --lint-only -DSYNTHESIS -Werror-USERFATAL -Isrc --top-module LM_axi_wrapper \
  -GAXI_AW=32 -GAXI_DW=32 -f filelists/lm_axi.f
```

## 最初のプログラムを追う

[加算テスト](tests/custom/lm-add-smoke.S)は19と23を足し、結果が42なら1、異なる場合は3を
`0x80001000` に書きます。成功には全4バイトの書き込みが必要です。
`relocated-smoke` は Direct と2種類の AXI モデルで、バイト・ハーフワードの
終了通知と値3のワード書き込みが失敗になることも確認します。
次のコマンドで加算テストを再実行できます。

```sh
ctest --test-dir build -V -R '^direct-lm-add-smoke$'
```

出力の `PASS:` を確認し、GTKWaveで `build/direct-lm-add-smoke.fst` を開くと波形を追えます。
パイプラインのログは `build/runs/<テスト名>/` にあります。
別のプログラムを試すには、`0x80000000` 起点のリトルエンディアンのワード列を
[変換スクリプト](scripts/elf2hex.py)でhex形式にして `simx_direct -q` または `simx -q` に渡します。
[リンカスクリプト](tests/custom/link.ld)も参照してください。

## リリース

同じ版を再現するときは[バージョンタグ](https://github.com/adachi6k/goma-lm/tags)を指定してください。
公開済みの版と `main` の未リリース分は[変更履歴](https://github.com/adachi6k/goma-lm/blob/main/CHANGELOG.md)で確認できます。

## ライセンス

[出典とライセンスの一覧](THIRD_PARTY_NOTICES.md)に、生成済みRTLの変更手順とバージョン間の互換性方針も記載しています。

Goma LM独自のソースと文書には[Apache-2.0](LICENSE)を適用します。
JTAG と PULP のライセンスは [OBI.md](OBI.md) に記載しています。
[生成済みデコーダ](src/rvdasm.sv)は命令エンコーディングの出典として
[riscv-opcodes](https://github.com/riscv/riscv-opcodes)を明記しています。
