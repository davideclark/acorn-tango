#!/bin/bash
# Simulate acorn_sdc (the Pico's SD card access) with GHDL: bash fpga/sim/run_sdc_tb.sh (in WSL or Linux).
set -e
cd "$(dirname "$0")"
W=$(mktemp -d)
ghdl -a --std=08 -frelaxed --workdir=$W ../common/acorn_spi_slave.vhd ../common/acorn_sdc.vhd acorn_sdc_tb.vhd
ghdl -e --std=08 -frelaxed --workdir=$W acorn_sdc_tb
ghdl -r --std=08 -frelaxed --workdir=$W acorn_sdc_tb --assert-level=error --stop-time=200ms
rm -rf $W
