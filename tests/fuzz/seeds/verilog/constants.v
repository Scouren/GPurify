module SUB (a, y);
  INV u1 (.A(a), .Y(y), .VDD(1'b1), .VSS(1'b0));
endmodule
module TOP (a, y, q, VDD, VSS);
  SUB s1 (.a(a), .y(y));
  REG r1 (.D(2'b10), .Q(q), .VDD(VDD), .VSS(VSS));
endmodule
