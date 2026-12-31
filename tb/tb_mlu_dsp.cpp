#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <random>

#include "Vmlu.h"
#include "verilated.h"

namespace {

// Use full products for the scalar reference, independently of RTL slicing.
uint32_t reference(bool dsp, unsigned op, uint32_t a, uint32_t b, unsigned n) {
    if (!dsp) {
        const int64_t x = int32_t(a);
        const int64_t y = int32_t(b);
        switch (op) {
            case 0: return a * b;
            case 1: return uint64_t(x * y) >> 32;
            case 2: return uint64_t(x * b) >> 32;
            case 3: return (uint64_t(a) * b) >> 32;
        }
    }
    if (op == 4) {
        const int64_t bound = int64_t{1} << n;
        return std::max(-bound, std::min(bound - 1, int64_t(int32_t(a))));
    }
    if (op == 3) return (b << 16) | uint16_t(a);
    uint32_t result = 0;
    for (unsigned shift : {0u, 16u}) {
        const uint16_t x = a >> shift;
        const uint16_t y = b >> shift;
        uint16_t lane = 0;
        switch (op) {
            case 0: lane = x + y; break;
            case 1: lane = uint32_t(int16_t(x) * int16_t(y)) >> 16; break;
            case 2: lane = x >> n; break;
            default: std::abort();
        }
        result |= uint32_t(lane) << shift;
    }
    return result;
}

struct Expected {
    bool valid;
    unsigned dst;
    uint32_t data;
};

}  // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vmlu dut;
    unsigned cycle = 0;
    Expected prev{};
    auto step = [&](bool dsp, unsigned op, uint32_t a, uint32_t b, unsigned n,
                    bool valid = true, bool flush = false, bool reset = false) {
        dut.rst = reset;
        dut.cm_flushpipe = flush;
        dut.ea_mlinstvld = valid;
        dut.ea_mldst = cycle % 32;
        dut.ea_dsp_valid = dsp;
        dut.ea_funct3 = op;
        dut.ea_aop = a;
        dut.ea_bop = b;
        dut.ea_dsp_imm = n;
        dut.clk = 0;
        dut.eval();
        dut.clk = 1;
        dut.eval();

        const Expected cur{valid && !reset, dut.ea_mldst, reference(dsp, op, a, b, n)};
        const bool high = !dsp && op != 0;
        const bool commit = prev.valid && !flush && !reset;
        if (dut.eb_mlvld != cur.valid || dut.eb_mldone != (cur.valid && !high) ||
            (cur.valid && (dut.eb_hisel != high || dut.eb_mldst != cur.dst ||
                           (!high && dut.eb_mldata != cur.data))) ||
            dut.ec_mldone != commit ||
            (commit && (dut.ec_mldst != prev.dst || dut.ec_mldata != prev.data))) {
            std::cerr << "MLU mismatch at cycle " << cycle << " dsp=" << dsp
                      << " op=" << op << " imm=" << n << std::hex
                      << " a=" << a << " b=" << b << " EB=" << dut.eb_mldata
                      << " expected=" << cur.data << " EC=" << dut.ec_mldata
                      << " expected=" << prev.data << "\n";
            std::exit(1);
        }
        prev = cur;
        ++cycle;
    };

    step(false, 0, 0, 0, 0, false, false, true);
    constexpr uint32_t edges[] = {0, 1, 0xffffffff, 0x7fffffff, 0x80000000,
                                  0xffff0001, 0x0001ffff, 0x80007fff, 0x7fff8000};
    for (auto a : edges) {
        for (auto b : edges) {
            for (unsigned op = 0; op < 4; ++op) {
                step(true, op, a, b, 0);
                step(false, op, a, b, 0);
            }
            for (unsigned n = 0; n < 16; ++n) step(true, 2, a, b, n);
        }
    }
    for (unsigned n = 0; n < 32; ++n) {
        const uint32_t k = 1u << n;
        for (uint32_t a : {k - 1, k, -k, -k - 1}) step(true, 4, a, 0, n);
    }

    // Bubbles, killed EB entries and back-to-back mixed scalar/packed traffic.
    std::mt19937 rng(509);
    for (unsigned i = 0; i < 50000; ++i) {
        const bool dsp = rng() & 1;
        const unsigned op = rng() % (dsp ? 5 : 4);
        const unsigned n = rng() % (dsp && op == 2 ? 16 : 32);
        const auto a = rng();
        const auto b = rng();
        const bool flush = i % 37 == 0;
        step(dsp, op, a, b, n, !flush && i % 17 != 0, flush, i % 113 == 0);
    }
    step(false, 0, 0, 0, 0, false);
    std::cout << "PASS: packed and scalar MLU, " << cycle << " cycles\n";
}
