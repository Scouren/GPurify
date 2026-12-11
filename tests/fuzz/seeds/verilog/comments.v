// a comment
(* top *)
module TOP (a, y, y2, d, VDD, VSS);
  input a; output y, y2; input [1:0] d;
  inout VDD, VSS;
  wire m;
  INV u1 (.Y(m), .VDD(VDD), .A(a), .VSS(VSS));
  INV u2 (m, y, VDD, VSS); /* in order */
  REG r1 (.D(d), .Q(q), .VDD(VDD), .VSS(VSS));
  assign y2 = y;
endmodule
