`ifndef OBI_PKG_SV
`define OBI_PKG_SV
`include "lm_region_pkg.sv"

// =============================================================================
// obi_pkg — PULP OBI (Open Bus Interface) type definitions
//
// Implements the basic OBI 1.x subset used by the LM core integration:
//   A-channel  (initiator → target) : addr, we, be, wdata, region + req handshake
//   R-channel  (target → initiator) : rdata, err            +  rvalid / gnt
//
// region is a typed LM integration extension preserved with the request.
// Generic fabric treats it as opaque; LM consumers use route.sram for SRAM
// membership independently of policy.forwardable. It is not a standard OBI
// wire-protocol field or an atomic/lock handshake.
//
// obi_req_t   : driven by the initiator (master)
// obi_resp_t  : driven by the target   (slave)
// =============================================================================
package obi_pkg;

    // -------------------------------------------------------------------------
    // A-channel payload (initiator → target, excluding req)
    // -------------------------------------------------------------------------
    typedef struct packed {
        logic [31:0] addr;   // byte address
        logic        we;     // write enable  (1 = write, 0 = read)
        logic [3:0]  be;     // byte enable   (one bit per byte lane)
        logic [31:0] wdata;  // write data
        // LM integration extension, not a standard OBI signal. Generic fabric
        // components preserve this payload without interpreting its fields.
        lm_region_pkg::request_attr_t region;
    } obi_a_t;

    // -------------------------------------------------------------------------
    // Initiator → target bundle  (A-channel req + payload)
    // -------------------------------------------------------------------------
    typedef struct packed {
        logic   req;   // request valid
        obi_a_t a;     // address / control / data payload
    } obi_req_t;

    // -------------------------------------------------------------------------
    // Target → initiator bundle  (A-channel gnt  +  R-channel rvalid/rdata/err)
    // -------------------------------------------------------------------------
    typedef struct packed {
        logic        gnt;    // A-channel grant  (req & gnt → transaction accepted)
        logic        rvalid; // R-channel response valid
        logic [31:0] rdata;  // R-channel read data (valid when rvalid = 1)
        logic        err;    // R-channel error flag
    } obi_resp_t;

endpackage

`endif // OBI_PKG_SV
