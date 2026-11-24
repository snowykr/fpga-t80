IVERILOG ?= iverilog
VVP ?= vvp
T80S_NETLIST ?= build/t80-netlist/t80s-1364.v
T80_REV := f7f776b54d67dcd6b19d3b97027dfbc6db6f14f4
T80_SOURCE := build/t80-eval/upstream
QUARTUS_SH ?= quartus_sh
# WAVES=vcd or WAVES=fst also writes build/waves/<bench>.<ext> for GTKWave.
WAVES ?=

ifneq ($(filter-out vcd fst,$(WAVES)),)
$(error WAVES must be empty, vcd, or fst)
endif

# $(call run_bench,<bench>[,<run directory below the repository root>])
run_bench = $(if $(WAVES),mkdir -p build/waves && )$(if $(2),cd $(2) && )$(VVP) \
	$(if $(2),../)build/$(1).vvp$(if $(WAVES), $(if $(filter fst,$(WAVES)),-fst )+dumpfile=$(if $(2),../)build/waves/$(1).$(WAVES))

.PHONY: sim sim-boot sim-sdram sim-sdhc sim-peripheral-bus sim-t80s-adapter sim-t80s-boot sim-t80s-system \
 sim-t80s-interrupt sim-de0cv-boot sim-de0cv-system sim-de0cv-diag sim-t80s roms check-roms prepare-t80 quartus-boot quartus-system quartus-diag
sim: sim-boot sim-sdram sim-sdhc sim-peripheral-bus sim-t80s-adapter

sim-boot: build/tb_boot.vvp rom/boot.hex
	$(call run_bench,tb_boot)

sim-sdram: build/tb_sdram.vvp
	$(call run_bench,tb_sdram)

sim-sdhc: build/tb_sdhc.vvp
	$(call run_bench,tb_sdhc)

sim-peripheral-bus: build/tb_peripheral_bus.vvp rom/boot.hex
	$(call run_bench,tb_peripheral_bus)

sim-t80s-adapter: build/tb_t80s_adapter.vvp
	$(call run_bench,tb_t80s_adapter)

sim-t80s-boot: build/tb_t80s_boot.vvp rom/boot.hex
	$(call run_bench,tb_t80s_boot)

sim-t80s-system: build/tb_t80s_system.vvp rom/sector_copy.hex
	$(call run_bench,tb_t80s_system)

sim-t80s-interrupt: build/tb_t80s_interrupt.vvp rom/interrupt.hex
	$(call run_bench,tb_t80s_interrupt)

# Every bench that needs the generated T80s netlist.
# sim-de0cv-diag also needs the netlist; it is left out because it takes about ten minutes.
sim-t80s: sim-t80s-boot sim-t80s-system sim-t80s-interrupt sim-de0cv-boot sim-de0cv-system

# ROM sources are rom/*.asm. Both targets need Docker for the pinned z80asm.
# boot.hex and sector_copy.hex stay hand-commented; only their bytes are checked.
ASM_ROM ?= python3 -I scripts/asm_rom.py
roms:
	$(ASM_ROM) build rom/interrupt.asm rom/interrupt.hex
	$(ASM_ROM) build rom/hw_diag.asm rom/hw_diag.hex
check-roms:
	$(ASM_ROM) check rom/boot.asm rom/boot.hex
	$(ASM_ROM) check rom/sector_copy.asm rom/sector_copy.hex
	$(ASM_ROM) check rom/interrupt.asm rom/interrupt.hex
	$(ASM_ROM) check rom/hw_diag.asm rom/hw_diag.hex

sim-de0cv-boot: build/tb_de0cv_boot.vvp rom/boot.hex
	$(call run_bench,tb_de0cv_boot,quartus)

sim-de0cv-system: build/tb_de0cv_system.vvp rom/sector_copy.hex
	$(call run_bench,tb_de0cv_system,quartus)

sim-de0cv-diag: build/tb_de0cv_diag.vvp rom/hw_diag.hex
	$(call run_bench,tb_de0cv_diag,quartus)

prepare-t80:
	@if test ! -e "$(T80_SOURCE)"; then \
		git clone --no-checkout https://github.com/mist-devel/T80.git "$(T80_SOURCE)" && \
		git -C "$(T80_SOURCE)" checkout --detach "$(T80_REV)" || exit 1; \
	fi
	@test "$$(git -C "$(T80_SOURCE)" rev-parse --show-prefix)" = "" && \
		test "$$(git -C "$(T80_SOURCE)" rev-parse HEAD)" = "$(T80_REV)" && \
		test -z "$$(git -C "$(T80_SOURCE)" status --porcelain --untracked-files=no)" || \
		{ echo "Expected an unmodified T80 checkout at $(T80_SOURCE) ($(T80_REV))" >&2; exit 1; }

# T80s simulation netlist. By default (needs Docker) it is reproducible: GHDL
# 5.0.1 from a digest-pinned Debian image at a fixed snapshot.debian.org
# timestamp. GHDL=<command> uses an installed GHDL instead, without Docker.
GHDL ?=
.PHONY: t80s-netlist lint synth-proxy
t80s-netlist: prepare-t80
	T80_NETLIST_GHDL="$(GHDL)" scripts/gen_t80s_netlist.sh $(T80_SOURCE) build/t80-netlist/t80s-1364.v

build/t80-netlist/t80s-1364.v:
	@echo "$@ is missing: run 'make t80s-netlist' (needs Docker), 'make t80s-netlist GHDL=ghdl' (installed GHDL), or pass T80S_NETLIST=<path>." >&2; exit 1

# lint and synth-proxy run the pinned OSS CAD Suite (fetched into build/tools/)
# in Docker. synth-proxy is open-source Yosys evidence, not Quartus evidence.
lint:
	scripts/lint.sh

synth-proxy: prepare-t80
	scripts/synth_proxy.sh

# Compile only: neither target programs hardware. Without a native Quartus,
# pass QUARTUS_SH="../scripts/quartus_docker.sh quartus_sh" (see that script).
# The pin check fails when the fitter did not honour a QSF pin assignment.
quartus-boot quartus-system quartus-diag: quartus-%: prepare-t80
	cd quartus && $(QUARTUS_SH) --flow compile de0cv_$*
	python3 scripts/check_quartus_pins.py quartus/de0cv_$*.qsf quartus/output_files/de0cv_$*.pin

build/tb_de0cv_boot.vvp: $(T80S_NETLIST) rtl/t80s_bus_adapter.sv rtl/boot_fabric.sv rtl/de0cv_boot.sv sim/tb_de0cv_boot.sv
build/tb_de0cv_system.vvp: $(T80S_NETLIST) rtl/t80s_bus_adapter.sv rtl/boot_fabric.sv rtl/peripheral_bus.sv \
 rtl/memory_system.sv rtl/sdram_ctrl.sv rtl/sdhc_reader.sv rtl/de0cv_system.sv sim/sdram_model.sv sim/sdhc_model.sv \
 sim/tb_de0cv_system.sv

build/tb_de0cv_diag.vvp: $(T80S_NETLIST) rtl/t80s_bus_adapter.sv rtl/boot_fabric.sv rtl/peripheral_bus.sv \
 rtl/memory_system.sv rtl/sdram_ctrl.sv rtl/sdhc_reader.sv rtl/de0cv_system.sv sim/sdram_model.sv sim/sdhc_model.sv \
 sim/tb_de0cv_diag.sv
build/tb_t80s_system.vvp: $(T80S_NETLIST) rtl/t80s_bus_adapter.sv rtl/boot_fabric.sv rtl/peripheral_bus.sv \
 rtl/memory_system.sv rtl/sdram_ctrl.sv rtl/sdhc_reader.sv sim/sdram_model.sv sim/sdhc_model.sv sim/tb_t80s_system.sv
build/tb_peripheral_bus.vvp: rtl/boot_fabric.sv rtl/peripheral_bus.sv sim/tb_peripheral_bus.sv
build/tb_t80s_boot.vvp: $(T80S_NETLIST) rtl/t80s_bus_adapter.sv rtl/boot_fabric.sv sim/tb_t80s_boot.sv
build/tb_t80s_interrupt.vvp: $(T80S_NETLIST) rtl/t80s_bus_adapter.sv rtl/boot_fabric.sv sim/tb_t80s_interrupt.sv
build/tb_t80s_adapter.vvp: rtl/t80s_bus_adapter.sv sim/tb_t80s_adapter.sv
build/tb_boot.vvp: rtl/boot_fabric.sv sim/tb_boot.sv
build/tb_sdram.vvp: rtl/sdram_ctrl.sv sim/sdram_model.sv sim/tb_sdram.sv
build/tb_sdhc.vvp: rtl/sdhc_reader.sv sim/sdhc_model.sv sim/tb_sdhc.sv

# wave_dump is an extra root that stays idle unless +dumpfile=<path> is given.
build/%.vvp: sim/wave_dump.sv
	mkdir -p $(@D)
	$(IVERILOG) -g2012 -Wall -s $* -s wave_dump -o $@ $^
