* Parameters, a global, a .model and CDL extensions: an inverter cell
* placed twice, once with its default width and once overridden, so the
* reader makes two rows of `inv`.
.global vdd vss
.param wn=1u
.model rmod r
.model cmod c
.subckt inv a y w=1u
*.PININFO a:I y:O
M0 y a vss vss nfet w=w l=0.15u
M1 y a vdd vdd pfet w='2*w'
+ l=0.15u $ the pull-up
.ends
.subckt top in out
*.CONNECT out out2
X1 in m inv
X2 m out inv w='3*wn'
R1 out n2 1k rmod
C1 n2 vss 1p $[cmod] $X=1 $Y=2
X3 n2 out2 / inv
.ends
