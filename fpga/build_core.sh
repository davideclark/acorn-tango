#!/bin/bash
# Build one multiboot core for Acorn-1 with Gowin 1.9.11.03 (Windows), started from WSL.
#
#   wsl -d Ubuntu-24.04 -- bash /mnt/c/Users/david/source/repos/acorn-tango/fpga/build_core.sh atom [--baseline|--slot0]
#
# --slot0 builds the core for flash address 0 (core ID 0, next core 0), so it is what starts at power-on: the phase 1
# test image, while the other cores in flash are still release builds that clash with a running Pico.
#
# The upstream submodule is never touched: its tree is copied to ~/acorn-build/<core> and patched there, the same way
# upstream's build.sh patches each core (core ID, next core's flash address, SPI speed, local multiboot.vhd). Without
# --baseline our bridge is added by patch_top.py (to the copy) and our pin file replaces upstream's (docs/design.md).
# Gowin: the Windows 1.9.11.03 by default. Cores built with 1.9.12.04 don't start on the board (2026-12-19: white or
# random screen). A Windows Gowin can't use the WSL tree, so the patched tree is copied to fpga/build-win/<core>
# (git-ignored) and built there. GOWIN_WIN=<gw_sh.exe as a /mnt/c path> picks another one; GOWIN_WIN= (empty) uses the
# WSL Gowin 1.9.12.04 and adds "-g1912" to the output name.
# DEBUG_LEDS=1: status report on the Tang's UART and LEDs, "-debug" in the output name.
# Output: fpga/out/<core>[-baseline|-slot0].fs/.bin (git-ignored) plus the Gowin reports.
set -euo pipefail

core_name=${1:?usage: build_core.sh atom|electron|beeb|master [--baseline|--slot0]}
mode=${2:-wrapper}

REPO=$(cd "$(dirname "$0")/.." && pwd)
UP=$REPO/upstream/TangNano20KMultiboot
GOWIN=${GOWIN:-$HOME/gowin-1.9.12.04}
GOWIN_WIN=${GOWIN_WIN-/mnt/c/Gowin/Gowin_V1.9.11.03_Education_x64/IDE/bin/gw_sh.exe}
FLAVOUR=tang20k_nodebugger_pitube

E=../../../src/common   # the Electron's and Atom's shared sources; osd = from the HDMI encoder up to the core's top
clk=sys_clk=27000000; phi2=phi2; clocks=sys_clk   # the bridge's clock; the core's clocks, for the timing constraints
case $core_name in
  # name     core id  project dir                                   root      next core's flash address
  beeb)     core=0; dir=BeebFpga/src/gowin/tang20k;                 root=../../../../..; next=00100000
            top=../src/bbc_micro_tang20k.vhd
            off=IncludeCoProExt,IncludeI2SAudio,IncludeSPDIFAudio,IncludeAnalogJS
            clk=clock_48=48000000; phi2=ext_tube_phi2; clocks="clock_48 clock_27 clock_96"
            osd=../../../common/hdmi/hdmi.vhd,../../../common/bbc_micro_core.vhd
            bbc_core=../../../common/bbc_micro_core.vhd ;;
  master)   core=1; dir=MasterFpga/src/gowin/tang20k;               root=../../../../..; next=00200000
            top=../src/bbc_micro_tang20k.vhd
            off=IncludeCoProExt,IncludeI2SAudio,IncludeSPDIFAudio,IncludeAnalogJS
            clk=clock_48=48000000; phi2=ext_tube_phi2; clocks="clock_48 clock_27 clock_96"
            osd=../../../common/hdmi/hdmi.vhd,../../../common/bbc_micro_core.vhd
            bbc_core=../../../common/bbc_micro_core.vhd ;;
  electron) core=2; dir=ElectronFpga/gowin/ElectronFpga_TangNano20K; root=../../../..;    next=00300000
            top=../src/ElectronFpga_TangNano20K.vhd
            osd=$E/hdmi/hdmi.vhd,$E/ElectronULAEnhanced.vhd,$E/ElectronFpga_core.vhd
            off=IncludeCoProExt,IncludeI2SAudio,IncludeSPDIFAudio ;;
  atom)     core=3; dir=AtomFpga/gowin/AtomFpga_TangNano20K;        root=../../../..;    next=00000000
            top=../src/AtomFpga_TangNano20K.vhd
            osd=$E/hdmi/hdmi.vhd,$E/AtomFpga_Core.vhd
            off=CImplCoProExt,CImplI2SAudio,CImplSPDIFAudio ;;
  *) echo "unknown core $core_name" >&2; exit 1 ;;
esac

if [ "$mode" = "--slot0" ]; then core_id=0; next=00000000; else core_id=$core; fi
# CORE_ID=-1 in the environment: no multiboot hand-over at all (upstream's default for a standalone core)
core_id=${CORE_ID:-$core_id}

WORK=$HOME/acorn-build/$core_name
echo "== copying the upstream tree to $WORK"
mkdir -p "$WORK"
rsync -a --delete --exclude .git "$UP/" "$WORK/"

cd "$WORK/$dir/$FLAVOUR"

# --- upstream build.sh's patches ------------------------------------------------------------------------------------
sed -i "s/\(IO_PORT \"key_conf.*\)DOWN/\1UP/" ../src/*.cst
sed -i "s#path=\".*multiboot.vhd#path=\"${root}/src/multiboot.vhd#" tang20k.gprj
sed -i "s/\(MULTIBOOT_SPI_FLASH_ADDRESS.*:\).*/\1 \"${next}\",/" impl/tang20k_process_config.json
sed -i "s/\(DOWNLOAD_SPEED.*:\).*/\1 \"250\/6\",/" impl/tang20k_process_config.json
sed -i "s/\(G_CORE_ID.*:=\).*/\1 ${core_id};/" src/board_config_pack.vhd
case $core in
  0) sed -i "s/\(G_CONFIG_MASTER.*:=\).*/\1 false;/" src/board_config_pack.vhd
     sed -i "s#path=\".*XPM_T65.vhd#path=\"${root}/src/XPM_T6502.vhd#" tang20k.gprj
     sed -i "s/set_false_path.*m128_mode.*//" src/board_timings.sdc ;;
  1) sed -i "s/\(G_CONFIG_BEEB.*:=\).*/\1 false;/" src/board_config_pack.vhd
     sed -i "s#path=\".*XPM_T65.vhd#path=\"${root}/src/XPM_T65C02.vhd#" tang20k.gprj ;;
  2) sed -i "s#path=\".*XPM_T65.vhd#path=\"${root}/src/XPM_T6502.vhd#" tang20k.gprj ;;
  3) mkdir -p impl/gwsynthesis && cp ./*.data impl/gwsynthesis ;;
esac

# BASE_SOUND=1 (Beeb, Master, for listening tests of --baseline): no Dock to read the jumpers from, so HDMI sound on and co-processor off
if [ -n "${BASE_SOUND:-}" ]; then
  sed -i "s/hdmi_audio_en <= jumper(4);/hdmi_audio_en <= '1';/; s/copro_mode    <= not jumper(2);/copro_mode    <= '0';/" ../src/bbc_micro_tang20k.vhd
  [ "$(grep -cE "hdmi_audio_en <= '1'; -- both jumper|copro_mode    <= '0'; -- 0 .on" ../src/bbc_micro_tang20k.vhd)" = 2 ] || { echo "BASE_SOUND: settings not found" >&2; exit 1; }
fi

# --- toolchain fixes (WSL Gowin 1.9.12 only, baseline too) ---------------------------------------------------------------------
# Gowin 1.9.12 can't map upstream's RAM_DualPort (the Electron ULA's RAM) to a supported block RAM mode
if [ "$core_name" = electron ] && [ -z "${GOWIN_WIN:-}" ]; then
  sed -i "s#path=\".*/RAM/RAM_DualPort.vhd\"#path=\"$REPO/fpga/electron/toolchain/RAM_DualPort.vhd\"#" tang20k.gprj
  grep -q "fpga/electron/toolchain/RAM_DualPort.vhd" tang20k.gprj || { echo "RAM_DualPort swap failed" >&2; exit 1; }
fi

# --- ours -------------------------------------------------------------------------------------------------------------
if [ "$mode" != "--baseline" ]; then
  echo "== adding the acorn-tango bridge"
  F=$REPO/fpga
  [ -n "${top:-}" ] || { echo "no acorn-tango support for $core_name yet" >&2; exit 1; }
  unlock=--unlock; [ "$mode" = "--slot0" ] && unlock=""   # only the cores of the full image may hand over
  # upstream's top (our copy) gets the bridge; it stays the top module (docs/design.md)
  python3 "$F/patch_top.py" "$top" --off "$off" --clk "$clk" --phi2 "$phi2" ${bbc_core:+--core "$bbc_core"} --osd "$osd" $unlock ${DEBUG_LEDS:+--debug-leds} ${LED_WALK:+--led-walk}
  # our pin file instead of upstream's
  sed -i "/type=\"file.cst\"/d" tang20k.gprj
  files=""
  for f in "$F"/common/*.vhd "$F"/$core_name/*.cst; do
    [ -e "$f" ] || continue
    case $f in *.vhd) t=file.vhdl ;; *.cst) t=file.cst ;; esac
    files="$files        <File path=\"$f\" type=\"$t\" enable=\"1\"/>\n"
  done
  sed -i "s#    </FileList>#${files}    </FileList>#" tang20k.gprj
  # SPDIF is switched off (its pin is the shield's): its clock no longer exists
  sed -i "/spdif_clk/d" src/board_timings.sdc
  cat >> src/board_timings.sdc <<SDC

// acorn-tango: the Pico's SPI clock (20 MHz), asynchronous to everything else (bytes cross by a synchroniser)
create_clock -name companion_clk -period 50 -waveform {0 25} [get_ports {companion_clk}] -add
set_clock_groups -asynchronous -group [get_clocks {companion_clk}] -group [get_clocks {$clocks}]
set_clock_groups -asynchronous -group [get_clocks {$clocks}] -group [get_clocks {companion_clk}]
SDC
  # (upstream already has "SSPI"/"MSPI" true = those dual-purpose pins used as ordinary I/O, as we need)
  suffix=""
  [ "$mode" = "--slot0" ] && suffix="-slot0"
else
  suffix="-baseline"
fi
[ "$core_id" = "-1" ] && suffix="$suffix-standalone"
[ -n "${DEBUG_LEDS:-}" ] && suffix="$suffix-debug"
[ -z "$GOWIN_WIN" ] && suffix="$suffix-g1912"

echo "== local changes:"
grep -n "MULTIBOOT_SPI_FLASH_ADDRESS\|DOWNLOAD_SPEED" impl/tang20k_process_config.json
grep -n "G_CORE_ID" src/board_config_pack.vhd

# --- Gowin, set up as upstream's CI does (amiga-tango notes) ----------------------------------------------------------
unset DISPLAY WAYLAND_DISPLAY
export QT_QPA_PLATFORM=offscreen
export LD_LIBRARY_PATH=$GOWIN/IDE/lib
rm -rf impl/pnr
echo "== Gowin (a few minutes)"
start=$(date +%s)
if [ -n "${GOWIN_WIN:-}" ]; then
  # a Windows program can't use the WSL tree: build in a copy on C:, with Windows paths to our own files
  WIN=$REPO/fpga/build-win/$core_name
  mkdir -p "$WIN"
  rsync -a --delete "$WORK/" "$WIN/"
  cd "$WIN/$dir/$FLAVOUR"
  sed -i 's#path="/mnt/c/#path="C:/#' tang20k.gprj
  unset LD_LIBRARY_PATH
  run_gowin() { "$GOWIN_WIN"; }
else
  run_gowin() { LD_PRELOAD=/lib/x86_64-linux-gnu/libfreetype.so.6 "$GOWIN/IDE/bin/gw_sh"; }
fi
run_gowin > "$WORK/gowin.log" 2>&1 <<EOF || true
open_project tang20k.gprj
run all
run close
EOF
echo "   took $(( $(date +%s) - start )) s, log $WORK/gowin.log"

OUT=$REPO/fpga/out
mkdir -p "$OUT"
if [ -f impl/pnr/tang20k.fs ] && [ -f impl/pnr/tang20k.bin ]; then
  # pad to the 1 MB slot here: truncate can't write through /mnt/c to the read-only file Gowin made
  cp impl/pnr/tang20k.bin "$WORK/$core_name.bin" && chmod u+w "$WORK/$core_name.bin" && truncate -s 1M "$WORK/$core_name.bin"
  rm -f "$OUT/$core_name$suffix.bin" "$OUT/$core_name$suffix.fs"
  cp "$WORK/$core_name.bin" "$OUT/$core_name$suffix.bin"
  cp impl/pnr/tang20k.fs "$OUT/$core_name$suffix.fs"
  cp impl/pnr/tang20k.rpt.txt "$OUT/$core_name$suffix.rpt.txt" 2>/dev/null || true
  cp impl/pnr/tang20k.tr.html "$OUT/$core_name$suffix.tr.html" 2>/dev/null || true
  echo "== built $OUT/$core_name$suffix.bin"
  grep -A12 "Resource Usage Summary" impl/pnr/tang20k.rpt.txt | head -16 || true
else
  echo "== BUILD FAILED, errors:"
  grep -i "error" "$WORK/gowin.log" | head -30
  exit 1
fi
