# AXI4-Lite and native interfaces / AXI・コア接続ガイド

[English README](README.md) · [日本語 README](README.ja.md) · [OBI](OBI.md) · [Small](target/small/README.md)

## Choose a top / トップの選択

| Top | Synthesis sources / 合成用一覧 | Connection / 接続 |
| --- | --- | --- |
| [LM_axi_wrapper](src/LM_axi_wrapper.sv) | [lm_axi.f](filelists/lm_axi.f) | One AXI4-Lite master for code and data / 命令・データ共用マスター |
| [LM](src/LM.sv) | [lm_core.f](filelists/lm_core.f) | Independent instruction and data ports / 命令・データ独立ポート |
| [LM_obi_wrapper](src/LM_obi_wrapper.sv) | [lm_obi_debug.f](filelists/lm_obi_debug.f) | [OBI with optional debug](OBI.md) / デバッグ機能を選択可能 |
| [Small core](target/small/direct.sv) | [rtl.f](target/small/rtl.f) | [Fixed one-cycle SRAM](target/small/README.md) / 固定1サイクル |
| [Small DSP core_dsp](target/small/dsp.md) | [rtl.f](target/small/rtl.f) | Shared SRAM / 固定1サイクル、独自命令あり |
| [Small core_dual](target/small/ports.md) | [rtl.f](target/small/rtl.f) | Separate instruction/data SRAM ports / 命令・データ独立、DSP選択可 |

Use one complete list. Each includes the common core and the synthesis decoder.
Keep `src` on the include path. The simulation decoder `rvdasm.sv` defines the
same module as `rvdasm_synth.sv`, so compile only one. Run these checks from
the package root with Verilator 5 on Ubuntu 24.04.

一覧は構成に応じて1つ選びます。共通のコアと合成用デコーダを含むため、
`src` をインクルードパスに指定し、同名モジュールを定義するシミュレーション用
`rvdasm.sv` は追加しません。配布物のルートで実行してください。

```sh
verilator --lint-only -DSYNTHESIS -Isrc --top-module LM -f filelists/lm_core.f
verilator --lint-only -DSYNTHESIS -Isrc -Werror-USERFATAL --top-module LM_axi_wrapper \
  -GAXI_AW=32 -GAXI_DW=32 -f filelists/lm_axi.f
verilator --lint-only -DSYNTHESIS -Isrc --top-module lm_axi_example \
  -f filelists/lm_axi.f examples/lm_axi_example.sv
verilator --lint-only -DSYNTHESIS -Isrc -Ivendor/pulp-platform/common_cells/include \
  --top-module LM_obi_wrapper tb/obi.vlt -f filelists/lm_obi_debug.f
(cd target/small && verilator --lint-only -DSYNTHESIS -I../../src --top-module core -f rtl.f)
```

[obi.vlt](tb/obi.vlt) scopes lint exceptions to specific PULP files.
Use it only with Verilator. For synthesis, keep the two OBI include paths.
The Small list resolves paths from `target/small`.

`tb/obi.vlt` は対象の PULP ファイルだけに適用する Verilator 用の設定です。
OBI の合成時は上記2つのインクルードパスを指定します。Small の一覧は
`target/small` からの相対パスです。

### B instruction subsets / B 拡張の個別選択

On `LM`, `LM_axi_wrapper` and `LM_obi_wrapper`, `ENABLE_BEXT` supplies the
default for each of `ENABLE_ZBA`, `ENABLE_ZBB` and `ENABLE_ZBS`. An explicit
setting overrides its own default. For Zba alone use
`#(.ENABLE_BEXT(0), .ENABLE_ZBA(1))`. With the default `ENABLE_BEXT=1`,
setting just `ENABLE_ZBS=0` keeps Zba and Zbb. Only the full combination sets
misa.B. See [Small DSP](target/small/dsp.md) for the Small presets.

従来の `ENABLE_BEXT` が3機能それぞれの既定値を決めます。
個別に指定した機能はその値を優先し、3機能すべてが有効な場合のみ
misa.B が立ちます。固定構成の `core` は従来どおりです。

### Indexed loads / 添字付きロード

`ENABLE_ZILX` selects the [RV32 Zilx draft 0.9 instructions](target/small/dsp.md).
The default is off on LM, AXI and OBI, and on for the Small DSP preset.
Zilx は批准前の仕様です。A拡張と独立して選択できます。

### Selected P instructions / P拡張の部分実装

`ENABLE_PEXT_SMALL_DSP` selects [five P draft 0.61 instructions](target/small/dsp.md)
(PADD.H, PMULH.H, PSRLI.H, SATI and PACK) and the xsat/xcsr flag.
LM, AXI and OBI default to off. Small DSP defaults to on.
Enable M or Zmmul for the shared multiplier. The switch leaves Zba, Zicond,
Zilx and the memory interface unchanged.

P草案0.61からPACKを含む5命令を選択実装しています。LM本体とAXI・OBIでは
既定で無効、Small DSPでは有効です。MまたはZmmulの乗算器を共用します。

## First boot / 起動とメモリ配置

1. Start with the [wired AXI master](examples/lm_axi_example.sv) and provide a
   slave as in [tb_LM](tb/tb_LM.sv). Use one clock. Assert active-high `rst`
   across rising clock edges. Reset the adapter and memory interface together
   so that stale responses cannot reach the next boot.
2. Load the [addition program](tests/custom/lm-add-smoke.S) at `RESET_VECTOR`
   (`0x80000000`). Direct and AXI fixtures use 2 MiB of little-endian RAM
   through `0x801fffff`. Keep side-effecting MMIO outside the forwarded RAM
   region. If RAM moves, update the linker layout, reset PC, address decoder,
   `REGIONS` and forwarding/atomic ranges together.
3. Release reset synchronously with the image ready. Expect a fetch at the
   reset PC and a full-word store of 1 to `0x80001000`. The testbench defines
   that completion address. Your system supplies its own termination device.

[接続例](examples/lm_axi_example.sv) に [AXI メモリモデル](tb/tb_LM.sv) 相当の
接続先を用意します。クロック立ち上がりで `rst=1` を与え、バス側にも古い応答を残しません。
`0x80000000` から 2 MiB のリトルエンディアン RAM に加算プログラムを置き、
クロックに同期してリセットを解除します。先頭からフェッチし、`0x80001000` に
全4バイト有効で 1 を書けば成功です。この終了通知先はテスト用です。
RAM 移動時にはリンク位置、リセット先、アドレスデコード、領域設定、転送・アトミック
対象を合わせ、副作用のある MMIO をストア転送領域から外してください。

## AXI4-Lite

- Connect each [axi_pkg](src/axi_pkg.sv) master output to the slave and its
  matching slave response back to the wrapper. Address and data widths are
  fixed at 32 bits with four byte strobes. Substitute your actual width
  parameters in the lint command. Gowin synthesis may ignore `$fatal`.
- Each transfer occurs on `VALID && READY`. Return one R response per accepted
  AR, in acceptance order across fetches and loads. The read FIFO holds up to
  `MAX_OUTSTANDING_R` requests (default 8, minimum 2). Stall AR if necessary.
- Accept AW and W in either order or together. Store the accepted half while
  the other stalls. The master holds only the pending half stable. Apply the
  write once and return one B after both transfers. One write can be
  outstanding. The next can start on the B handshake edge.
- The wrapper and example default to `ENABLE_PRECISE_MEMORY=0`. On an
  instruction fetch, an R response with SLVERR or DECERR can still supply
  instruction data. The core does not see a fetch error in this mode.
  If instruction memory can return errors, set `ENABLE_PRECISE_MEMORY=1`
  and provide a trap handler. An error on a fetch that reaches execution
  raises an instruction access fault (cause 1). A fetch discarded after
  a branch redirect still needs its response but must not cause a trap.
- A is off by default. Before setting `ENABLE_AEXT=1` and
  `ASSUME_SINGLE_MASTER_ATOMIC_REGION=1`, ensure LM is the sole master in
  **every** atomic region. Check `ATOMIC_BASE`, `ATOMIC_MASK` and any second
  region. The local lock drains LM traffic only. DMA writes cannot invalidate
  LR/SC reservations through the wrapper. Leave A off for shared atomic RAM.

[型定義](src/axi_pkg.sv) の各マスター出力と対応するスレーブ応答を接続します。
アドレスとデータは各32ビット、ストローブは4ビットです。Gowin 合成では `$fatal` が
無視される場合があるため、接続時の幅で事前に lint してください。
`VALID && READY` で受理し、命令・データを通して AR 順に R を1回ずつ返します。
未完了読み出しの上限は既定8件、設定の最小値は2件です。
AW と W は順不同で、先に受理した側を保存し、両方揃ったら一度だけ書いて B を返します。
未完了書き込みは最大1件で、B 受理と同時に次を開始できます。

ラッパーと接続例の既定値は `ENABLE_PRECISE_MEMORY=0` です。命令フェッチ時に
SLVERR または DECERR が返ってもコアにエラーが伝わらず、応答データが命令として
実行される場合があります。命令メモリがエラーを返す構成では
`ENABLE_PRECISE_MEMORY=1` に設定し、トラップハンドラを用意してください。
実行経路のフェッチエラーは命令アクセス例外（原因コード 1）になります。
分岐で破棄されるフェッチにも応答を返しますが、そのエラーでは例外を起こしません。

A 拡張は既定で無効です。上記2つのパラメータを有効にできるのは全アトミック領域で
LM だけがアクセスする場合です。内部ロックは DMA を排除できず、外部書き込みで
LR/SC 予約を無効化することもできません。

## Native LM ports / コア直接接続

Follow [tb_LM_direct](tb/tb_LM_direct.sv) for the queued LSU with registered
responses. Sample these signals on rising edges. Neither response port has
a ready input from the memory system's perspective.

| Port | Acceptance / 受理 | Response / 応答 |
| --- | --- | --- |
| Instruction | `ireq && iready` samples byte address `iaddr` | `irvalid` with `irdata` and `ierror` |
| Data | `dreq && dready` samples `daddr`, `dwrite`, `dwdata` and `dstrb` | `drvalid` with `derror` for **both** loads and stores, `drdata` for loads |

Return exactly one response per accepted request, in order within each
port. For a simple SRAM, register each response for the next cycle. A data
response can coincide with a new request only if it completes an older one.
Return the aligned 32-bit word for a load. Use `dstrb[i]` to select byte
`dwdata[8*i +: 8]` on stores. Before acceptance, a redirect can change
`iaddr`. Even after a redirect, complete all previously accepted fetches.

For a first integration, disable `ENABLE_AEXT` explicitly on LM (default
on). Tie `atomic_lock_gnt`, reservation snoop inputs, `external_write_pending`,
unused IRQs, `debug_req`, debug addresses and `mtime_value` low for this
configuration with internal time and no debug. For atomics, implement the
lock and reservation protocol at the memory boundary.

[直接接続例](tb/tb_LM_direct.sv) のように立ち上がりで表の信号を受理し、ポートごとに
受理順に1回ずつ応答します。応答には待ちを掛けられません。まずは翌サイクル応答を
使います。ストアにも完了応答が必要で、データ要求の受理と同時に返せるのは
以前の要求への応答だけです。ロードは整列した32ビットワードを返し、ストアは
`dstrb` で指定したバイトだけを書きます。分岐で受理前の命令アドレスが変わることが
あります。受理済みフェッチには分岐後も応答してください。
LM 単体では A 拡張が既定で有効です。初回は明示的に無効化し、内部時刻を使い、
ロック許可・スヌープ・外部書き込み保留・割り込み・デバッグ・外部時刻入力を 0 にします。

## What the package tests / 配布版の検証範囲

The [CTest definitions](CMakeLists.txt) exercise the configurations below.
Use the [build instructions](README.md) first. The tests cover selected
programs and interfaces. RTL availability alone does not establish ISA
conformance, a working operating system or timing closure.

[テスト定義](CMakeLists.txt) は次の構成を対象にします。[ビルド手順](README.ja.md) の
実行後に確認できます。RTL の収録だけでは ISA 適合、OS 起動、タイミング達成を保証できません。

| Feature / 機能 | Included / 収録 | Tested here and limits / 検証内容と制限 |
| --- | --- | --- |
| ISA | RV32I, M or Zmmul, A, Zba/Zbb/Zbs, Zicond | Direct and AXI run selected integer, CSR, M and LR/SC・AMO tests. AXI Zmmul and Small check DIV/REM traps. Small tests all eight B subset selections and Zicond on/off. / 整数・CSR・乗除算・アトミックの抜粋と除算禁止例外を確認。Small で B の全8構成と Zicond の有効・無効を確認。 |
| Privilege / 特権 | M, optional U and S | Direct and AXI run in M. OBI enables M/U with PMA and precise memory. No S-mode boot or U-mode compliance test. / OBI は M/U 構成。S 起動と U 適合試験は対象外。 |
| Translation and caches / 変換・キャッシュ | [Sv32](src/lm_sv32_mmu.sv), PMP, [I](src/lm_icache.sv) and [D](src/lm_dcache.sv) caches, Zicbom | Bare, caches off. No page walks, protection matrix or cache maintenance checks. / 変換・キャッシュ無効。ページテーブル探索、保護設定の網羅、キャッシュ管理は未検証。 |
| Debug / デバッグ | [OBI and Gowin JTAG](OBI.md) | [OBI smoke](tb/tb_obi_smoke.sv) checks SRAM, MMIO, reset and SBA. Invalid abstract register numbers can alias GPRs. Use defined register numbers only. / 未定義番号が汎用レジスタを指す場合があるため、定義済み番号に限定。 |
| System / システム | RTL and Verilator fixtures | No Linux image, board project, FPGA timing or hardware acceptance test. / Linux イメージ、ボード一式、実機試験、タイミング検証は対象外。 |

```sh
ctest --test-dir build --no-tests=error --output-on-failure -R '^(axi-split-rv32ua-p-amo|obi-smoke|direct-lm-add-smoke)$'
```
