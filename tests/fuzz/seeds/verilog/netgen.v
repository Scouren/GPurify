`define USE_POWER_PINS
module TOP (d, q, w, z,
`ifdef USE_POWER_PINS
  VDD, VSS
`endif
);
  input [1:0] d; output [1:0] q; output [1:0] z; input [3:0] w;
`ifdef USE_POWER_PINS
  inout VDD; inout VSS;
`endif
  wire n;
  INV u [1:0] (.A(d), .Y(q), .VDD(VDD), .VSS(VSS));
  REG r [0:1] (.D(w), .Q(z), .VDD(VDD), .VSS(VSS));
  INV t (.A(d[0]), .Y(n), .VDD(VDD), .VSS(VSS));
endmodule
