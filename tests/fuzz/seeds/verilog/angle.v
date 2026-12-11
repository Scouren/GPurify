module TOP (d, q, VDD, VSS);
  input [1:0] d;
  REG r1 (.D(d), .Q(q), .VDD(VDD), .VSS(VSS));
endmodule
