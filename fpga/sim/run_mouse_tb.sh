#!/bin/bash
# Simulate our PS/2 mouse against the Beeb's AMX mouse controller with GHDL: bash fpga/sim/run_mouse_tb.sh (WSL or Linux).
set -e
cd "$(dirname "$0")"
M=../../upstream/TangNano20KMultiboot/BeebFpga/src/common/mouse
W=$(mktemp -d)
ghdl -a --std=08 -frelaxed -fsynopsys --workdir=$W ../common/ps2_dev.vhd ../common/acorn_mouse.vhd \
    $M/ps2interface.vhd $M/quadrature_fsm.vhd $M/quadrature_controller.vhd acorn_mouse_tb.vhd
ghdl -e --std=08 -frelaxed -fsynopsys --workdir=$W acorn_mouse_tb
ghdl -r --std=08 -frelaxed -fsynopsys --workdir=$W acorn_mouse_tb --assert-level=error --stop-time=300ms --ieee-asserts=disable
rm -rf $W
