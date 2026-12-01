# -------------------------------------------------------------------------------------------------
# Copyright (C) 2023 Advanced Micro Devices, Inc
# SPDX-License-Identifier: MIT
# ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- ---- --

set overlay_name [lindex $argv 0]
set design_name [lindex $argv 0]

# Open project
open_project ./${overlay_name}/${overlay_name}.xpr

# Start from a clean top-level synthesis every time (also resets impl_1, which depends on it).
# Without this, a rebuild fails with [Vivado 12-1088] Step 'write_bitstream' needs to be reset.
# IP out-of-context checkpoints are kept.
reset_run synth_1

# Call implement
launch_runs impl_1 -to_step write_bitstream -jobs 12
wait_on_run impl_1

