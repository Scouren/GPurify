`define WIDTH 1
module TOP (a, y,
`ifdef USE_POWER_PINS
  VDD, VSS,
`endif
  d);
  input [`WIDTH:0] d;
  INV u1 (.A(a), .Y(y)
`ifdef USE_POWER_PINS
    , .VDD(VDD), .VSS(VSS)
`elsif NEVER
    , .VDD(NEVER)
`endif
  );
`ifndef USE_POWER_PINS
  REG r1 (.D(d), .Q(q));
`else
  REG r1 (.D(d), .Q(q), .VDD(VDD), .VSS(VSS));
`endif
endmodule
