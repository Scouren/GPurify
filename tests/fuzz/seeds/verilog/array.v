module TOP (d, q, w, z, VDD, VSS);
  input [1:0] d; output [1:0] q, z; input [3:0] w;
  INV u [1:0] (.A(d), .Y(q), .VDD(VDD), .VSS(VSS));
  REG r [0:1] (w, z, VDD, VSS);
endmodule
