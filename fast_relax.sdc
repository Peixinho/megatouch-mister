# Test revision only (ao486_fast): the core runs at <= 30 MHz on these builds, so
# time the CPU clock domain for a third of its nominal 90 MHz. Not for releases.
set clk_sys_relax {*|pll|pll_inst|altera_pll_i|*[0].*|divclk}
set_multicycle_path -from [get_clocks $clk_sys_relax] -to [get_clocks $clk_sys_relax] -setup 3
set_multicycle_path -from [get_clocks $clk_sys_relax] -to [get_clocks $clk_sys_relax] -hold 2
