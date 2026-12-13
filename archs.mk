# Declarative architecture registry for banked-mpm.
#
# To register a new architecture <name>, append <name> to ARCHS and define:
#   ARCH_<name>_TOP        := <top_module_name>
#   ARCH_<name>_SRCS       := <space-separated RTL source files>
#   ARCH_<name>_FIFO_DEPTH := <default FIFO_DEPTH variable or value>

RTL_COMMON := rtl/simple_ram.sv rtl/reorder_queue.sv

ARCHS := omega fully_connected dp_omega dp_fully_connected

ARCH_omega_TOP        := omega_multi_port_memory
ARCH_omega_SRCS       := $(RTL_COMMON) rtl/basic_switch_ff.sv rtl/omega_network_ff.sv rtl/linked_list_fifo.sv rtl/omega_multi_port_memory.sv
ARCH_omega_FIFO_DEPTH  = $(FIFO_DEPTH)

ARCH_fully_connected_TOP        := fully_connected_multi_port_memory
ARCH_fully_connected_SRCS       := $(RTL_COMMON) rtl/std_fifo.sv rtl/arbiter.sv rtl/cross_bar.sv rtl/fully_connected_multi_port_memory.sv
ARCH_fully_connected_FIFO_DEPTH  = $(FC_FIFO_DEPTH)

ARCH_dp_omega_TOP        := dp_omega_multi_port_memory
ARCH_dp_omega_SRCS       := rtl/simple_tdp_ram.sv rtl/reorder_queue.sv rtl/basic_switch_ff.sv rtl/omega_network_ff.sv rtl/linked_list_fifo.sv rtl/dp_omega_half.sv rtl/dp_omega_multi_port_memory.sv
ARCH_dp_omega_FIFO_DEPTH  = $(FIFO_DEPTH)

ARCH_dp_fully_connected_TOP        := dp_fully_connected_multi_port_memory
ARCH_dp_fully_connected_SRCS       := rtl/simple_tdp_ram.sv rtl/reorder_queue.sv rtl/std_fifo.sv rtl/arbiter.sv rtl/cross_bar.sv rtl/dp_fully_connected_half.sv rtl/dp_fully_connected_multi_port_memory.sv
ARCH_dp_fully_connected_FIFO_DEPTH  = $(FC_FIFO_DEPTH)
