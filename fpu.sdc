# x87 FPU multicycle constraints, from kblood/ao486_MiSTer fpu-x87 ao486.sdc (see there for the
# reasoning): the FPU parks multi-cycle ops for >= 13 clocks before it captures their results.
set fpu_dst [get_registers {*u_execute_fpu|z_lat* *u_execute_fpu|flags_lat* *u_fpu_csr|* *u_fpu_regfile|* \
                            *u_transc|x_reg* *u_transc|xred_reg* *u_transc|expd_reg* \
                            *u_transc|u_reg* *u_transc|den_reg* *u_transc|qq_reg* \
                            *u_transc|qhiS_reg* *u_transc|qloF_reg* *u_transc|sin_reg* *u_transc|cos_reg* \
                            *u_transc|b_reg* *u_transc|a_reg_hold* \
                            *u_div|a_reg* *u_div|b_reg* \
                            *u_div|a_sign_reg* *u_div|a_exp_reg* *u_div|a_sig_reg* \
                            *u_div|b_sign_reg* *u_div|b_exp_reg* *u_div|b_sig_reg* \
                            *u_floatx80_remainder|a_reg* *u_floatx80_remainder|b_reg* *u_floatx80_remainder|rnd_reg* \
                            *u_floatx80_remainder|a_sign_n_reg* *u_floatx80_remainder|a_exp_n_reg* *u_floatx80_remainder|a_sig_n_reg* \
                            *u_floatx80_remainder|b_sign_n_reg* *u_floatx80_remainder|b_exp_n_reg* *u_floatx80_remainder|b_sig_n_reg* \
                            *u_floatx80_sqrt|a_reg* \
                            *u_floatx80_sqrt|a_sign_n_reg* *u_floatx80_sqrt|a_exp_n_reg* *u_floatx80_sqrt|a_sig_n_reg* \
                            *u_int64_to_bcd|val_reg* \
                            *u_bcd_to_int64|bcd_reg* \
                            *u_transc|arith_a* *u_transc|arith_b* *u_transc|t_reg* *u_transc|z* \
                            *write_inst|wr_fpu_store_data*}]
set_multicycle_path -to $fpu_dst -setup 12
set_multicycle_path -to $fpu_dst -hold  11
set fpu_fsm_self [get_registers {*u_transc|settle* *u_transc|cnt* *u_transc|phase*}]
set fpu_fsm_src  [remove_from_collection [get_registers {*u_execute_fpu|* *u_fpu_regfile|* *u_fpu_csr|*}] $fpu_fsm_self]
set fpu_fsm_dst  [get_registers {*u_transc|*}]
set_multicycle_path -from $fpu_fsm_src -to $fpu_fsm_dst -setup 12
set_multicycle_path -from $fpu_fsm_src -to $fpu_fsm_dst -hold  11
set fpu_src    [get_registers {*u_execute_fpu|* *u_fpu_regfile|* *u_fpu_csr|*}]
set fpu_eflags [get_registers {*write_inst|wr_fpu_eflags_value* *write_register_inst|cflag *write_register_inst|pflag *write_register_inst|zflag}]
set_multicycle_path -from $fpu_src -to $fpu_eflags -setup 12
set_multicycle_path -from $fpu_src -to $fpu_eflags -hold  11
set fpu_bsrc [get_registers {*u_execute_fpu|mem_data_lat* *u_execute_fpu|mem80_hi_lat*}]
set fpu_blat [get_registers {*u_execute_fpu|b_lat*}]
set_multicycle_path -from $fpu_bsrc -to $fpu_blat -setup 12
set_multicycle_path -from $fpu_bsrc -to $fpu_blat -hold  11
set fpu_divsrc [get_registers {*u_div|a_reg* *u_div|b_reg*}]
set fpu_divdst [get_registers {*u_div|num_reg* *u_div|den_reg*}]
set_multicycle_path -from $fpu_divsrc -to $fpu_divdst -setup 3
set_multicycle_path -from $fpu_divsrc -to $fpu_divdst -hold  2
