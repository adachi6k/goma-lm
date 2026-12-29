#include <unistd.h>
#include "test_output.h"
#include <getopt.h>
#include <verilated.h>
//#include <verilated_vcd_c.h>
#include <verilated_fst_c.h>
#if VM_COVERAGE
#include <verilated_cov.h>
#endif
#include <iostream>
#include <string>
#include "svdpi.h"
#include "Vtb_LM.h"
#include "Vtb_LM__Dpi.h"

vluint64_t main_time = 0; // Current simulation time
                          // This is a 64-bit integer to reduce wrap over issues and
                          // allow modulus.  You can also use a double, if you wish.

double sc_time_stamp () { // Called by $time in Verilog
    return main_time;     // converts to double, to match
                          // what SystemC does
}


int main(int argc, char **argv, char **env)
{
    constexpr int OPT_DEPIPE_FILTER_DEBUG_MODE = 1000;

    int opt;
    const std::string default_hex = lm_default_hex(argv[0]);
    const char *mem_name = nullptr;
    uint32_t max_cycles = 100000;
    int quiet = 0;
    int depipe_filter_debug_mode = 0;
    const char *sig_file = nullptr;
    uint32_t sig_begin = 0;
    uint32_t sig_end = 0;
    uint32_t tohost_addr = 0;  // 0 = use default (0x80001000)

    Verilated::commandArgs(argc, argv);

    static struct option long_options[] = {
        {"depipe-filter-debug-mode", no_argument, nullptr, OPT_DEPIPE_FILTER_DEBUG_MODE},
        {nullptr, 0, nullptr, 0}
    };

    while ((opt = getopt_long(argc, argv, "hqc:s:b:e:t:", long_options, nullptr)) != -1) {
        switch (opt) {
        case OPT_DEPIPE_FILTER_DEBUG_MODE:
            depipe_filter_debug_mode = 1;
            break;
        case 'h':
            printf("Usage: %s [OPTIONS] [HEXFILE]\n", argv[0]);
            printf("\n");
            printf("Run the LM RISC-V processor simulation.\n");
            printf("\n");
            printf("Arguments:\n");
            printf("  HEXFILE          Path to the memory image file in hex format.\n");
            printf("                   Defaults to %s if omitted.\n", default_hex.c_str());
            printf("\n");
            printf("Options:\n");
            printf("  -c <N>           Maximum number of simulation cycles (default: 100000).\n");
            printf("                   Use 0 to disable the cycle limit.\n");
            printf("  -q               Quiet mode: suppress per-transaction log messages.\n");
            printf("  -s <file>        Dump signature to <file> on test completion.\n");
            printf("  -b <addr>        Begin address of signature region (hex, e.g. 0x80002000).\n");
            printf("  -e <addr>        End address of signature region (hex, e.g. 0x80002100).\n");
            printf("  -t <addr>        Override tohost address (hex, default: 0x80001000).\n");
            printf("  --depipe-filter-debug-mode\n");
            printf("                   Filter out depipe lines only during debug-mode cycles.\n");
            printf("  -h               Show this help message and exit.\n");
            return 0;
        case 'q':
            quiet = 1;
            break;
        case 'c':
            max_cycles = (uint32_t)strtoul(optarg, nullptr, 0);
            break;
        case 's':
            sig_file = optarg;
            break;
        case 'b':
            sig_begin = (uint32_t)strtoul(optarg, nullptr, 0);
            break;
        case 'e':
            sig_end = (uint32_t)strtoul(optarg, nullptr, 0);
            break;
        case 't':
            tohost_addr = (uint32_t)strtoul(optarg, nullptr, 0);
            break;
        default: /* '?' */
            fprintf(stderr, "Try '%s -h' for usage information.\n", argv[0]);
            return -1;
        }
    }

    Vtb_LM* top = new Vtb_LM;

    top->quiet = quiet;
    top->depipe_filter_debug_mode = depipe_filter_debug_mode;
    top->max_cycles = max_cycles;
    top->mtohost_addr = (tohost_addr != 0) ? tohost_addr : 0x80001000;

    while (optind < argc) {
        //        printf("non-opt=%s \n", argv[optind]);
        mem_name = strdup(argv[optind]);
        optind++;
    }


    top->rst = 1;

    // Readmemh by DPI-C
    // Verilated::scopesDump();                     // for debug
    svSetScope(svGetScopeFromName("TOP.tb_LM"));
    if (mem_name == NULL) {
        mem_name = default_hex.c_str();
    }
    printf("mem_name = %s\n", mem_name);
    top->do_readmemh_file(mem_name);


    // Waveform
    Verilated::traceEverOn(true);
    //  VerilatedVcdC* tfp = new VerilatedVcdC;
    VerilatedFstC* tfp = new VerilatedFstC;
    top->trace(tfp, 99);  // Trace 99 levels of hierarchy
    //  tfp->open("./simx.vcd");
    tfp->open(lm_fst_path("./simx.fst"));

    // Main Loop
    while (!Verilated::gotFinish()) {
        top->clk = 0;
        top->eval();
        tfp->dump(main_time);
        main_time++;
        top->clk = 1;
        top->eval();
        tfp->dump(main_time);
        main_time++;

        if (main_time > 20 && top->rst) {
            top->rst = 0;
        }
    }

    int passed = top->pass;

    printf ("%s: %s\n",
            (passed ? "PASS" : "FAIL"),
            mem_name);

    // Dump the signature region if requested (riscv-arch-test support).
    if (sig_file && sig_begin < sig_end) {
        svSetScope(svGetScopeFromName("TOP.tb_LM"));
        top->dump_signature(sig_file, sig_begin, sig_end);
    }


    top->final();

    // Write per-test coverage data for later merging and analysis.
    // Must be called BEFORE delete top so the Verilator coverage context
    // (owned by the model) is still alive when the data is written.
    // Derive output filename from the hex file basename, e.g.:
    //   path/to/rv32ui-p-add.hex  ->  coverage_rv32ui-p-add.dat
    {
        std::string cov_out;
        if (mem_name) {
            std::string base(mem_name);
            size_t slash = base.find_last_of("/\\");
            if (slash != std::string::npos) base = base.substr(slash + 1);
            size_t dot = base.rfind('.');
            if (dot != std::string::npos) base = base.substr(0, dot);
            cov_out = "coverage_" + base + ".dat";
        } else {
            cov_out = "coverage_unknown.dat";
        }
#if VM_COVERAGE
#ifdef LM_COVERAGE_TAG
        cov_out.insert(9, LM_COVERAGE_TAG "_");
#endif
        VerilatedCov::write(lm_coverage_path(cov_out).c_str());
#endif
    }

    delete top;
    tfp->close();
    exit(passed ? 0 : 1);
}
