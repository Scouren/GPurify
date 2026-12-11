module TOP (input [1:0] d, output \q , inout VDD, VSS);
  wire [1:0] x;
  REG r1 (.D({d[0], d[1]}), .Q(x[1]), .VDD(VDD), .VSS(VSS));
  INV u1 (.A(x[1]), .Y(q), .VDD(VDD), .VSS());
endmodule
