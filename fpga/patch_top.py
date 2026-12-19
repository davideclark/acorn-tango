"""Patch a copy of an upstream multiboot top level for the Amiga Tango shield (run by fpga/build_core.sh).

  python3 patch_top.py <top.vhd>

Done to the build directory's copy only, never to the submodule. Upstream's own top stays the top module (an extra
level of hierarchy above it breaks Gowin's SDRAM inference). Changes:
  * the Dock-facing ports (PS/2 keyboard, 74LV165 chain) and the ports whose pins the shield uses for other things
    (VGA/PiTube, I2S, PWM audio, SPDIF, pa_en) become internal signals of the same names
  * btn1 becomes btn1_pin; btn1 = btn1_pin or the Pico's reset hold, so the power-up reset and the multiboot check
    wait for the Pico's settings
  * new ports for the Pico link and the DB9 ports, wired to acorn_tango_bridge
  * the external co-processor (PiTube on the VGA pins), I2S and SPDIF generics are switched off
"""
import re
import sys

INTERNAL = ["ps2_clk", "ps2_data", "js_clk", "js_load_n", "js_data",
            "vga_r", "vga_r_n", "vga_g", "vga_g_n", "vga_b", "vga_b_n", "vga_hs", "vga_vs",
            "i2s_mclk", "i2s_bclk", "i2s_lrclk", "i2s_din", "pa_en", "audiol", "audior", "audio_spdif"]
GENERICS_OFF = ["CImplCoProExt", "CImplI2SAudio", "CImplSPDIFAudio"]

NEW_PORTS = """
        -- acorn-tango: Pico 2 W (FPGA-Companion SPI link) and the shield's DB9 ports
        companion_ss    : in    std_logic;
        companion_clk   : in    std_logic;
        companion_din   : in    std_logic;
        companion_dout  : out   std_logic;
        companion_intn  : out   std_logic;
        joya            : in    std_logic_vector(5 downto 0);
        joyb            : in    std_logic_vector(5 downto 0);
"""

BRIDGE = """
    --------------------------------------------------------
    -- acorn-tango: the Pico 2 W in place of the Dock
    --------------------------------------------------------

    btn1 <= btn1_pin or acorn_machine_reset;

    acorn_bridge : entity work.acorn_tango_bridge
        generic map (CLK_HZ => 27_000_000, CORE_ID => G_CORE_ID)
        port map (
            clk            => sys_clk,
            companion_ss   => companion_ss,
            companion_clk  => companion_clk,
            companion_din  => companion_din,
            companion_dout => companion_dout,
            companion_intn => companion_intn,
            joya           => joya,
            joyb           => joyb,
            buttons        => btn2 & btn1_pin,
            machine_reset  => acorn_machine_reset,
            ps2_clk        => ps2_clk,
            ps2_data       => ps2_data,
            js_clk         => js_clk,
            js_load_n      => js_load_n,
            js_data        => js_data
        );

"""


def main(path):
    src = open(path, encoding="utf-8").read()

    ent_start = src.index("\nentity ")
    port_start = src.index("port", src.index("generic", ent_start))
    ent_end = src.index("\nend entity", port_start)
    head, ports, tail = src[:port_start], src[port_start:ent_end], src[ent_end:]

    # generics off
    for g in GENERICS_OFF:
        head, n = re.subn(rf"(\n\s*{g}\s*:\s*boolean\s*:=)[^;\n]*", r"\1 false", head)
        if n != 1:
            sys.exit(f"generic {g} found {n} times")

    # ports -> signals
    decls = []
    for p in INTERNAL:
        m = re.search(rf"\n\s*{p}\s*:\s*(?:in|out|inout)\s+([^;\n]*?)\s*;[^\n]*", ports)
        if not m:
            sys.exit(f"port {p} not found")
        decls.append(f"    signal {p} : {m.group(1)};")
        ports = ports[:m.start()] + ports[m.end():]
    ports, n = re.subn(r"(\n\s*)btn1(\s*:)", r"\1btn1_pin\2", ports)
    if n != 1:
        sys.exit("btn1 port not found")
    decls.append("    signal btn1 : std_logic;")
    decls.append("    signal acorn_machine_reset : std_logic;")
    # new ports go in front of the first remaining port after key_conf (never the last port: it has no ';')
    k = ports.index("\n", ports.index("key_conf"))
    ports = ports[:k + 1] + NEW_PORTS.lstrip("\n") + ports[k + 1:]
    src = head + ports + tail

    # signal declarations after "architecture ... is"
    m = re.search(r"\narchitecture\s+\w+\s+of\s+\w+\s+is[^\n]*\n", src)
    src = src[:m.end()] + "\n    -- acorn-tango: ports made internal\n" + "\n".join(decls) + "\n" + src[m.end():]

    # pa_en drove 'Z' onto a pin; now an internal signal, so drive a level (1 = what the pull-up gave)
    src = re.sub(r"(pa_en\s*<=\s*'0'\s*when\s*pa_en_dout\s*=\s*'0'\s*else\s*)'Z'", r"\1'1'", src)

    # the bridge before the last "end architecture"
    k = src.rindex("\nend architecture")
    src = src[:k] + "\n" + BRIDGE + src[k + 1:]

    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print(f"patched {path}: {len(INTERNAL)} ports made internal, bridge added")


if __name__ == "__main__":
    main(sys.argv[1])
