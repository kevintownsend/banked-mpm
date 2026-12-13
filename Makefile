# Unified build, verification, benchmark, and synthesis Makefile (SystemVerilog / Verilator)

include archs.mk

ARCH           ?=
PORTS          ?= 4
WIDTH          ?= 64
FRAGMENT_DEPTH ?= 512
REORDER_DEPTH  ?= 64
FIFO_DEPTH     ?= 64
FC_FIFO_DEPTH  ?= 32
BENCH_CYCLES   ?= 10000
TOP            ?= omega_multi_port_memory
PART           ?= xc7a200tfbg676-2
CLK_PERIOD     ?= 4.000
OUT_CSV        ?=
YOSYS_JSON     ?=
WITH_VIVADO    ?= 0

BUILD_DIR := build

COMMA := ,
SPACE := $(subst ,, )

TARGET_ARCHS := $(if $(strip $(ARCH)),$(ARCH),$(ARCHS))

define validate_archs
$(foreach a,$(TARGET_ARCHS),$(if $(ARCH_$(a)_TOP),,$(error Unknown ARCH '$(a)'. Registered ARCHS: $(ARCHS))))
endef

VERILATOR_LINT_FLAGS := --lint-only -Wall -Irtl
VERILATOR_SIM_FLAGS  := --binary --timing -Wall -j 0 -Wno-fatal -Irtl

.PHONY: all list-archs lint unit test test-omega test-fc test-matrix bench bench-omega bench-fc compare synth-yosys synth-vivado paper clean

all: lint unit test

list-archs:
	@echo "Registered architectures (ARCHS):"
	@$(foreach a,$(ARCHS), \
		echo "  $(a): TOP=$(ARCH_$(a)_TOP) FIFO_DEPTH=$(ARCH_$(a)_FIFO_DEPTH) SRCS=$(ARCH_$(a)_SRCS)";)

lint:
	$(call validate_archs)
	@set -e; \
	$(foreach a,$(TARGET_ARCHS), \
		echo "==> Linting $(ARCH_$(a)_TOP) [arch=$(a)] (WIDTH=64, PORTS=8)"; \
		verilator $(VERILATOR_LINT_FLAGS) --top-module $(ARCH_$(a)_TOP) $(ARCH_$(a)_SRCS); \
		echo "==> Linting $(ARCH_$(a)_TOP) [arch=$(a)] (WIDTH=8, PORTS=4)"; \
		verilator $(VERILATOR_LINT_FLAGS) -GWIDTH=8 -GPORTS=4 --top-module $(ARCH_$(a)_TOP) $(ARCH_$(a)_SRCS);)

define run_unit
	@echo "==> Unit test: $(1)"
	verilator $(VERILATOR_SIM_FLAGS) $(3) --Mdir $(BUILD_DIR)/unit_$(1) --top-module $(1) $(2) tb/unit/$(1).sv
	./$(BUILD_DIR)/unit_$(1)/V$(1)
endef

unit: $(BUILD_DIR)
	$(call run_unit,simple_tdp_ram_tb,rtl/simple_tdp_ram.sv,)
	$(call run_unit,std_fifo_tb,rtl/std_fifo.sv,)
	$(call run_unit,arbiter_tb,rtl/std_fifo.sv rtl/arbiter.sv,)
	$(call run_unit,cross_bar_tb,rtl/std_fifo.sv rtl/arbiter.sv rtl/cross_bar.sv,)
	$(call run_unit,reorder_queue_tb,rtl/reorder_queue.sv,)
	$(call run_unit,omega_network_ff_tb,rtl/basic_switch_ff.sv rtl/omega_network_ff.sv,)
	$(call run_unit,linked_list_fifo_tb,rtl/linked_list_fifo.sv,-Wno-UNOPTFLAT)

$(BUILD_DIR):
	@mkdir -p $(BUILD_DIR)

test: $(BUILD_DIR)
	$(call validate_archs)
	@set -e; \
	$(foreach a,$(TARGET_ARCHS), \
		echo "==> Functional test: $(ARCH_$(a)_TOP) [arch=$(a)] (PORTS=$(PORTS), WIDTH=$(WIDTH), FRAGMENT_DEPTH=$(FRAGMENT_DEPTH), REORDER_DEPTH=$(REORDER_DEPTH), FIFO_DEPTH=$(ARCH_$(a)_FIFO_DEPTH))"; \
		verilator $(VERILATOR_SIM_FLAGS) --Mdir $(BUILD_DIR)/test_$(a) \
			-DDUT_MODULE=$(ARCH_$(a)_TOP) -DDUT_ARCH=$(a) \
			-GPORTS=$(PORTS) -GWIDTH=$(WIDTH) -GFRAGMENT_DEPTH=$(FRAGMENT_DEPTH) \
			-GREORDER_DEPTH=$(REORDER_DEPTH) -GFIFO_DEPTH=$(ARCH_$(a)_FIFO_DEPTH) \
			--top-module multi_port_memory_tb $(ARCH_$(a)_SRCS) tb/multi_port_memory_gold.sv tb/multi_port_memory_tb.sv; \
		./$(BUILD_DIR)/test_$(a)/Vmulti_port_memory_tb;)

test-omega:
	@$(MAKE) --no-print-directory test ARCH=omega

test-fc:
	@$(MAKE) --no-print-directory test ARCH=fully_connected

test-matrix:
	$(call validate_archs)
	@$(MAKE) --no-print-directory test ARCH="$(ARCH)" PORTS=4  WIDTH=8  FRAGMENT_DEPTH=256 REORDER_DEPTH=32 FIFO_DEPTH=32 FC_FIFO_DEPTH=32
	@$(MAKE) --no-print-directory test ARCH="$(ARCH)" PORTS=4  WIDTH=64 FRAGMENT_DEPTH=512 REORDER_DEPTH=64 FIFO_DEPTH=64 FC_FIFO_DEPTH=32
	@$(MAKE) --no-print-directory test ARCH="$(ARCH)" PORTS=8  WIDTH=64 FRAGMENT_DEPTH=512 REORDER_DEPTH=64 FIFO_DEPTH=64 FC_FIFO_DEPTH=32
	@$(MAKE) --no-print-directory test ARCH="$(ARCH)" PORTS=16 WIDTH=32 FRAGMENT_DEPTH=256 REORDER_DEPTH=32 FIFO_DEPTH=32 FC_FIFO_DEPTH=32

bench: $(BUILD_DIR)
	$(call validate_archs)
	@set -e; \
	$(foreach a,$(TARGET_ARCHS), \
		echo "==> Benchmark: $(ARCH_$(a)_TOP) [arch=$(a)] (PORTS=$(PORTS), WIDTH=$(WIDTH), REORDER_DEPTH=$(REORDER_DEPTH), FIFO_DEPTH=$(ARCH_$(a)_FIFO_DEPTH))"; \
		verilator $(VERILATOR_SIM_FLAGS) --Mdir $(BUILD_DIR)/bench_$(a) \
			-DDUT_MODULE=$(ARCH_$(a)_TOP) -DDUT_ARCH=$(a) \
			-GPORTS=$(PORTS) -GWIDTH=$(WIDTH) -GFRAGMENT_DEPTH=$(FRAGMENT_DEPTH) \
			-GREORDER_DEPTH=$(REORDER_DEPTH) -GFIFO_DEPTH=$(ARCH_$(a)_FIFO_DEPTH) -GBENCH_CYCLES=$(BENCH_CYCLES) \
			--top-module multi_port_memory_bench $(ARCH_$(a)_SRCS) tb/multi_port_memory_gold.sv tb/multi_port_memory_bench.sv; \
		./$(BUILD_DIR)/bench_$(a)/Vmulti_port_memory_bench $(if $(strip $(OUT_CSV)),+out_csv=$(OUT_CSV),);)

bench-omega:
	@$(MAKE) --no-print-directory bench ARCH=omega

bench-fc:
	@$(MAKE) --no-print-directory bench ARCH=fully_connected

compare: $(BUILD_DIR)
	$(call validate_archs)
	python3 scripts/compare.py \
		--archs "$(TARGET_ARCHS)" \
		--ports $(PORTS) \
		--width $(WIDTH) \
		--fragment-depth $(FRAGMENT_DEPTH) \
		--reorder-depth $(REORDER_DEPTH) \
		--fifo-depth $(FIFO_DEPTH) \
		--fc-fifo-depth $(FC_FIFO_DEPTH) \
		--cycles $(BENCH_CYCLES) \
		$(if $(filter 1,$(WITH_VIVADO)),--with-vivado --part $(PART),)

synth-yosys: $(BUILD_DIR)
	$(call validate_archs)
	@set -e; \
	$(foreach a,$(TARGET_ARCHS), \
		echo "==> Yosys synthesis check: $(ARCH_$(a)_TOP) [arch=$(a)]"; \
		yosys -q -p "read_verilog -sv -DSYNTHESIS $(ARCH_$(a)_SRCS); chparam -set PORTS $(PORTS) -set WIDTH $(WIDTH) -set FRAGMENT_DEPTH $(FRAGMENT_DEPTH) -set REORDER_DEPTH $(REORDER_DEPTH) -set FIFO_DEPTH $(ARCH_$(a)_FIFO_DEPTH) $(ARCH_$(a)_TOP); hierarchy -check -top $(ARCH_$(a)_TOP); proc; opt; check -assert; $(if $(strip $(YOSYS_JSON)),tee -o $(YOSYS_JSON) stat -json,stat)";)

VIVADO_ARCH     := $(if $(strip $(ARCH)),$(strip $(ARCH)),$(strip $(foreach a,$(ARCHS),$(if $(filter $(TOP),$(ARCH_$(a)_TOP)),$(a),))))
VIVADO_TOP       = $(ARCH_$(VIVADO_ARCH)_TOP)
VIVADO_SRCS_CSV  = $(subst $(SPACE),$(COMMA),$(strip $(ARCH_$(VIVADO_ARCH)_SRCS)))
VIVADO_FIFO      = $(ARCH_$(VIVADO_ARCH)_FIFO_DEPTH)

synth-vivado: $(BUILD_DIR)
	$(if $(VIVADO_ARCH),,$(error Unknown ARCH '$(ARCH)' or TOP '$(TOP)'. Registered ARCHS: $(ARCHS)))
	$(if $(ARCH_$(VIVADO_ARCH)_TOP),,$(error Unknown ARCH '$(VIVADO_ARCH)'. Registered ARCHS: $(ARCHS)))
	@echo "==> Vivado out-of-context synthesis: $(VIVADO_TOP) [arch=$(VIVADO_ARCH)] (PORTS=$(PORTS), PART=$(PART))"
	vivado -mode batch -nojournal -nolog -source synth/vivado.tcl -tclargs \
		$(VIVADO_TOP) $(PART) $(PORTS) $(WIDTH) $(FRAGMENT_DEPTH) $(REORDER_DEPTH) $(VIVADO_FIFO) $(BUILD_DIR)/vivado_$(VIVADO_TOP) "$(VIVADO_SRCS_CSV)"

paper:
	@echo "==> Building draft paper PDF in docs/paper_draft"
	$(MAKE) -C docs/paper_draft

clean:
	rm -rf $(BUILD_DIR) obj_dir vivado *.vcd *.vvp *.csv *.jou *.log *.str .Xil work transcript
	$(MAKE) -C docs/paper_draft clean
