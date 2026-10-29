# Usage:
#   make ARCH=single_cycle|pipeline   integration test (tb/<ARCH>/<ARCH>_top_tb.py)
#   make ARCH=single_cycle SPIKE=1    differential test against Spike (tb/<ARCH>/<ARCH>_spike_tb.py)
#   make TEST=<module>                unit test for one module (tb/<dir>/<module>_tb.py)
#   make ... PARAMS="P=V"             either test with top-level parameter overrides (space-separated)
#   make clean                        remove all build output
SIM = verilator
TOPLEVEL_LANG = verilog
export PYTHONPATH := $(CURDIR)/tb:$(PYTHONPATH)

PKG_SOURCES = \
	$(CURDIR)/rtl/pkg/rv32i_pkg.sv \
	$(CURDIR)/rtl/pkg/alu_pkg.sv \
	$(CURDIR)/rtl/pkg/lsu_pkg.sv \
	$(CURDIR)/rtl/pkg/controller_pkg.sv

# The memories default to absolute image paths for Quartus, so simulation overrides them
INSTR_MEM_IMAGE_PATH = $(CURDIR)/hex/instr/default.hex
DATA_MEM_IMAGE_PATH  = $(CURDIR)/hex/data/default.hex

ifdef TEST  # Unit test: <module> must match exactly one rtl/*/<module>.sv
	ifdef ARCH
        $(error Pass either TEST or ARCH, not both)
	endif
	TEST_SOURCES = $(wildcard $(CURDIR)/rtl/*/$(TEST).sv)
	ifneq ($(words $(TEST_SOURCES)),1)
        $(error TEST=$(TEST) must match exactly one rtl/*/$(TEST).sv, found: $(or $(TEST_SOURCES),none))
	endif
	TEST_DIR = $(notdir $(patsubst %/,%,$(dir $(TEST_SOURCES))))

	# One build directory per module and parameter set, so switching between them always rebuilds
	SIM_BUILD = build/unit/$(TEST)$(subst $() ,,$(addprefix _,$(PARAMS)))
	VERILOG_SOURCES = $(PKG_SOURCES) $(TEST_SOURCES)
	COCOTB_TOPLEVEL = $(TEST)
	COCOTB_TEST_MODULES = tb.$(TEST_DIR).$(TEST)_tb

	ifneq ($(filter %data_memory,$(TEST)),)
		COMPILE_ARGS += -GIMAGE_PATH='"$(DATA_MEM_IMAGE_PATH)"'
	else ifneq ($(filter %instruction_memory,$(TEST)),)
		COMPILE_ARGS += -GIMAGE_PATH='"$(INSTR_MEM_IMAGE_PATH)"'
	endif
else ifdef ARCH  # Architecture-specific integration test
	TOP = $(ARCH)_$(if $(SPIKE),spike,top)
	SIM_BUILD = build/$(TOP)$(subst $() ,,$(addprefix _,$(PARAMS)))
	VERILOG_SOURCES = $(PKG_SOURCES) $(wildcard $(CURDIR)/rtl/common/*.sv) $(wildcard $(CURDIR)/rtl/$(ARCH)/*.sv)
	COCOTB_TOPLEVEL = $(TOP)
	COCOTB_TEST_MODULES = tb.$(ARCH).$(TOP)_tb
	COMPILE_ARGS += -GINSTR_MEM_IMAGE_PATH='"$(INSTR_MEM_IMAGE_PATH)"' -GDATA_MEM_IMAGE_PATH='"$(DATA_MEM_IMAGE_PATH)"'
	COMPILE_ARGS += $(if $(SPIKE),+define+SPIKE_MEMORY_MAP)  # Moves INSTR_ADDR_RESET to Spike's memory base
else ifeq ($(MAKECMDGOALS),clean)
	SIM_BUILD = build
else
    $(error ARCH or TEST is required, for example: make ARCH=single_cycle, or make TEST=alu)
endif

COMPILE_ARGS += $(addprefix -G,$(PARAMS))
EXTRA_ARGS += --trace --trace-fst --trace-structs

include $(shell cocotb-config --makefiles)/Makefile.sim
