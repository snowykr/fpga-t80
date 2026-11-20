create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]

# KEY0 drives only the asynchronous assertion of the reset synchronizer.
# Deassertion and the subsequent synchronous reset paths remain timed.
set_false_path -from [get_ports {KEY0}] -to [get_registers {*reset_pipe*}]
# The indicator LEDs have no external sampling clock or timing requirement.
set_false_path -to [get_ports {LEDR[*]}]
