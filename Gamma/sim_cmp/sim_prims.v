// sim_prims.v — заглушки Xilinx-примитивов для поведенческой симуляции
// (в фиттере XC95108 это глобальные буферы; в iverilog - сквозные провода)
module BUFG(input I, output O);   assign O = I; endmodule
module BUFGSR(input I, output O); assign O = I; endmodule
