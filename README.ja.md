# Goma LM — 32ビットRISC-Vコア

<p align="center">
  <img src="assets/goma-lm.png" alt="Goma LM" width="382">
</p>

[English](README.md) · 日本語

Goma LMは、SystemVerilogで記述した5段インオーダーのRV32IMコアです。
この配布版には[コア本体](src/LM.sv)、[AXI4-Liteラッパー](src/LM_axi_wrapper.sv)、
Verilator用のシミュレータ2種類を収録しています。次のパッケージを導入すれば、
Git、サブモジュール、ネットワーク接続、FPGA開発ツールは不要です。

Goma（ごま）はプロセッサファミリー名、LMはこのコアのグレード名です。
RTLのモジュール名は `LM` です。

## Ubuntu 24.04でビルドしてテストする

```sh
sudo apt-get update
sudo apt-get install build-essential cmake ninja-build verilator python3 \
  zlib1g-dev liblz4-dev gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf
cmake -S . -B build -G Ninja
cmake --build build -j 4
ctest --test-dir build --no-tests=error --output-on-failure -j 4
```

ビルド時に[7本のテストプログラム](tests/custom/)をアセンブルします。
加算、前方分岐、ストアとロードのバイト位置、`mconfigptr` CSR、LR/SC、アトミックメモリ操作を
両方のモデルで確認します。乗算結果の転送タイミングはDirectで確認します。
基本版は合計**13件**です。ScreenV版では8本目のプログラムでOBI接続を確認する
`screenv-obi` が加わり、合計**14件**になります。接続手順と外部RTLの
ライセンス表示はScreenV版の `SCREENV.md` にあります。

| モデル | 実行ファイル | テストベンチ |
| --- | --- | --- |
| Direct（1サイクル応答） | `build/simx_direct` | [tb_LM_direct](tb/tb_LM_direct.sv) |
| AXI4-Lite（シングルマスター） | `build/simx` | [tb_LM](tb/tb_LM.sv) |

両テストベンチでRV32Aを有効にしています。AXIラッパー単体では既定で無効です。
有効にする場合は、アトミック操作の対象領域にアクセスするマスターが1つであることを保証し、
`ASSUME_SINGLE_MASTER_ATOMIC_REGION=1` を指定してください。
テストはMモード、Sv32とL1キャッシュ無効で実行します。
OBIとGowinデバッグ回路はScreenV版に収録しています。
FPGAボード用プロジェクトとLinuxイメージは別管理です。

## 最初のプログラムを追う

[加算テスト](tests/custom/lm-add-smoke.S)は19と23を足し、結果が42なら1、異なる場合は3を
`0x80001000` に書きます。次のコマンドでこのテストだけを再実行できます。

```sh
ctest --test-dir build -V -R '^direct-lm-add-smoke$'
```

出力の `PASS:` を確認し、GTKWaveで `build/direct-lm-add-smoke.fst` を開くと波形を追えます。
パイプラインのログは `build/runs/<テスト名>/` にあります。
別のプログラムを試すには、`0x80000000` 起点のリトルエンディアンのワード列を
[変換スクリプト](scripts/elf2hex.py)でhex形式にして `simx_direct -q` または `simx -q` に渡します。
[リンカスクリプト](tests/custom/link.ld)も参照してください。

## ライセンス

Goma LM独自のソースと文書には[Apache-2.0](LICENSE)を適用します。
[生成済みデコーダ](src/rvdasm.sv)は命令エンコーディングの出典として
[riscv-opcodes](https://github.com/riscv/riscv-opcodes)を明記しています。
