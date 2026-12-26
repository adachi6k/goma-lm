`ifndef AXI_PKG_SV
`define AXI_PKG_SV

package axi_pkg;

  // AXI4-Lite Address Width
  localparam int unsigned AXI_AW = 32;
  // AXI4-Lite Data Width
  localparam int unsigned AXI_DW = 32;

  // Default AxPROT: unprivileged, non-secure, data access (AXI4 spec A3.4.4)
  localparam logic [2:0] AXI_PROT_DEFAULT = 3'b010;

  // Write Address Channel (Master -> Slave)
  typedef struct packed {
    logic [AXI_AW-1:0] awaddr;
    logic [2:0]        awprot;
    logic              awvalid;
  } aw_master_t;

  // Write Address Channel (Slave -> Master)
  typedef struct packed {
    logic              awready;
  } aw_slave_t;

  // Write Data Channel (Master -> Slave)
  typedef struct packed {
    logic [AXI_DW-1:0] wdata;
    logic [AXI_DW/8-1:0] wstrb;
    logic                wvalid;
  } w_master_t;

  // Write Data Channel (Slave -> Master)
  typedef struct packed {
    logic                wready;
  } w_slave_t;

  // Write Response Channel (Slave -> Master)
  typedef struct packed {
    logic [1:0] bresp;
    logic       bvalid;
  } b_slave_t;

  // Write Response Channel (Master -> Slave)
  typedef struct packed {
    logic       bready;
  } b_master_t;

  // Read Address Channel (Master -> Slave)
  typedef struct packed {
    logic [AXI_AW-1:0] araddr;
    logic [2:0]        arprot;
    logic              arvalid;
  } ar_master_t;

  // Read Address Channel (Slave -> Master)
  typedef struct packed {
    logic              arready;
  } ar_slave_t;

  // Read Data Channel (Slave -> Master)
  typedef struct packed {
    logic [AXI_DW-1:0] rdata;
    logic [1:0]        rresp;
    logic              rvalid;
  } r_slave_t;

  // Read Data Channel (Master -> Slave)
  typedef struct packed {
    logic              rready;
  } r_master_t;

endpackage

`endif // AXI_PKG_SV
