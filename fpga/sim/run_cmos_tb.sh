#!/bin/bash
# Simulate acorn_cmos (the Master's CMOS RAM for the Pico) with GHDL: bash fpga/sim/run_cmos_tb.sh (WSL or Linux).
set -e
cd "$(dirname "$0")"
W=$(mktemp -d)
ghdl -a --std=08 -frelaxed --workdir=$W ../common/acorn_cmos.vhd acorn_cmos_tb.vhd
ghdl -e --std=08 -frelaxed --workdir=$W acorn_cmos_tb
ghdl -r --std=08 -frelaxed --workdir=$W acorn_cmos_tb --assert-level=error --stop-time=10ms
rm -rf $W
