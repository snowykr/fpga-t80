create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_clock_uncertainty

# KEY0 drives only the asynchronous assertion of the reset synchronizer.
# Deassertion and the subsequent synchronous reset paths remain timed.
set_false_path -from [get_ports {KEY0}] -to [get_registers {*reset_pipe*}]
# The indicator LEDs have no external sampling clock or timing requirement.
set_false_path -to [get_ports {LEDR[*]}]

# Deliberately not constrained yet, so the Timing Analyzer lists them as
# unconstrained instead of reporting a margin nobody derived:
# - DRAM_*: needs the part marked on U7 (speed and temperature grade), a
#   chosen DRAM_CLK phase, and board delays. See AGENTS.md.
# - SD_*: SCK is at most 6.25 MHz and generated from CLOCK_50 by logic.
