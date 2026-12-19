"""Patch a copy of an upstream multiboot top level for the Amiga Tango shield (run by fpga/build_core.sh).

  python3 patch_top.py <top.vhd> --off <generic,...> [--debug-leds]

Done to the build directory's copy only, never to the submodule. Upstream's own top stays the top module (an extra
level of hierarchy above it breaks Gowin's SDRAM inference). Changes:
  * the Dock-facing ports (PS/2 keyboard, 74LV165 chain) and the ports whose pins the shield uses for other things
    (VGA/PiTube, I2S, PWM audio, SPDIF, pa_en) become internal signals of the same names
  * btn1 becomes btn1_pin; btn1 = btn1_pin or the Pico's reset hold, so the power-up reset and the multiboot check
    wait for the Pico's settings
  * new ports for the Pico link and the DB9 ports, wired to acorn_tango_bridge
  * where upstream let go of one of those ports ('Z'), it now drives '1' (what the pull-up gave)
  * the generics named by --off are switched off: per core, the external co-processor (PiTube on the VGA pins),
    I2S, SPDIF and anything else that drives the removed pins (the Electron's I2C on the audio pins)
"""
import re
import sys

INTERNAL = ["ps2_clk", "ps2_data", "js_clk", "js_load_n", "js_data",
            "vga_r", "vga_r_n", "vga_g", "vga_g_n", "vga_b", "vga_b_n", "vga_hs", "vga_vs",
            "i2s_mclk", "i2s_bclk", "i2s_lrclk", "i2s_din", "pa_en", "audiol", "audior", "audio_spdif"]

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
    led_pin <= LED_EXPR;   -- the LEDs are active low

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
            js_data        => js_data,
            dbg            => acorn_dbg,
            spi_count      => acorn_spi_count
        );

"""


# diagnostic builds: a status line on the UART. b = bridge (5 kbd toggle, 4 'R' set, 3 status read, 2 interrupt
# to the Pico, 1 machine held in reset, 0 blink); the LEDs show the same bits; s = SPI bytes; c = core (7 powerup_reset_n,
# 6 hard_reset_n, 5 mem_ready, 3 phi2, 2 btn1)
DBG_UART = """
    acorn_dbg_uart : entity work.acorn_dbg_uart
        generic map (CLK_HZ => 27_000_000)
        port map (
            clk => sys_clk,
            b   => "00" & acorn_dbg,
            s   => acorn_spi_count,
            c   => powerup_reset_n & hard_reset_n & mem_ready & '0' & phi2 & btn1 & "00",
            tx  => uart_tx_pin
        );

"""


def main(path, generics_off, debug_leds=False):
    src = open(path, encoding="utf-8").read()

    ent_start = src.index("\nentity ")
    port_start = src.index("port", src.index("generic", ent_start))
    ent_end = src.index("\nend entity", port_start)
    head, ports, tail = src[:port_start], src[port_start:ent_end], src[ent_end:]

    # generics off
    for g in generics_off:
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
    # led -> led_pin: normally upstream's LEDs, in a diagnostic build the bridge's state
    ports, n = re.subn(r"(\n\s*)led(\s*:)", r"\1led_pin\2", ports)
    if n != 1:
        sys.exit("led port not found")
    decls.append("    signal led : std_logic_vector(5 downto 0);")
    decls.append("    signal acorn_dbg : std_logic_vector(5 downto 0);")
    decls.append("    signal acorn_spi_count : std_logic_vector(7 downto 0);")
    # uart_tx -> uart_tx_pin: normally the core's serial output, in a diagnostic build our status report
    ports, n = re.subn(r"(\n\s*)uart_tx(\s*:)", r"\1uart_tx_pin\2", ports)
    if n != 1:
        sys.exit("uart_tx port not found")
    decls.append("    signal uart_tx : std_logic;")
    decls.append("    signal acorn_machine_reset : std_logic;")
    # new ports go in front of the first remaining port after key_conf (never the last port: it has no ';')
    k = ports.index("\n", ports.index("key_conf"))
    ports = ports[:k + 1] + NEW_PORTS.lstrip("\n") + ports[k + 1:]
    src = head + ports + tail

    # signal declarations after "architecture ... is"
    m = re.search(r"\narchitecture\s+\w+\s+of\s+\w+\s+is[^\n]*\n", src)
    src = src[:m.end()] + "\n    -- acorn-tango: ports made internal\n" + "\n".join(decls) + "\n" + src[m.end():]

    # ports that let go ('Z') are internal signals now: drive '1' instead, what a pull-up gave on the pin
    # (pa_en, the Electron's I2C on the audio pins, ...). Only plain "<name> <= ...;" statements are changed.
    arch = src.index(m.group(0))
    body = src[arch:]
    for p in INTERNAL:
        body = re.sub(rf"(\n\s*{p}\s*<=[^;]*;)", lambda mm: mm.group(1).replace("'Z'", "'1'"), body)
    src = src[:arch] + body

    # the bridge before the last "end architecture"
    # diagnostic LEDs: only led 0-2 can be seen on this board (green, yellow, red); 3-5 carry the bridge's flags
    led_expr = ("not (acorn_dbg(5 downto 3) & hard_reset_n & powerup_reset_n & mem_ready)" if debug_leds
                else "led")
    if "--led-walk" in sys.argv:
        # LED order test: led 0 alone for 4 s, then leds 1..5 one second each
        led_expr = "not acorn_walk"
        src = src.replace("    signal acorn_dbg : std_logic_vector(5 downto 0);",
                          "    signal acorn_dbg : std_logic_vector(5 downto 0);\n    signal acorn_walk : std_logic_vector(5 downto 0);\n"
                          "    signal acorn_walk_t : integer range 0 to 9 * 27_000_000 := 0;", 1)
        WALK = """
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if acorn_walk_t = 9 * 27_000_000 - 1 then acorn_walk_t <= 0; else acorn_walk_t <= acorn_walk_t + 1; end if;
        end if;
    end process;
    acorn_walk <= "000001" when acorn_walk_t < 4 * 27_000_000 else
                  "000010" when acorn_walk_t < 5 * 27_000_000 else
                  "000100" when acorn_walk_t < 6 * 27_000_000 else
                  "001000" when acorn_walk_t < 7 * 27_000_000 else
                  "010000" when acorn_walk_t < 8 * 27_000_000 else
                  "100000";
"""
    else:
        WALK = ""
    bridge = BRIDGE.replace("LED_EXPR", led_expr) + WALK
    bridge += DBG_UART if debug_leds else "    uart_tx_pin <= uart_tx;\n\n"
    k = src.rindex("\nend architecture")
    src = src[:k] + "\n" + bridge + src[k + 1:]

    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print(f"patched {path}: {len(INTERNAL)} ports made internal, bridge added")


if __name__ == "__main__":
    args = sys.argv[1:]
    off = args[args.index("--off") + 1].split(",") if "--off" in args else []
    main(args[0], off, "--debug-leds" in args)
