"""Patch a copy of an upstream multiboot top level for the Amiga Tango shield (run by fpga/build_core.sh).

  python3 patch_top.py <top.vhd> --off <generic,...> [--clk <signal>=<Hz>] [--phi2 <signal>] [--core <bbc_micro_core.vhd>]
                       --osd <hdmi.vhd,...,core.vhd> [--debug-leds]

Done to the build directory's copy only, never to the submodule. Upstream's own top stays the top module (an extra
level of hierarchy above it breaks Gowin's SDRAM inference). Changes:
  * the Dock-facing ports (PS/2 keyboard, 74LV165 chain) and the ports whose pins the shield uses for other things
    (VGA/PiTube, I2S, PWM audio, SPDIF, pa_en) become internal signals of the same names
  * btn1 becomes btn1_pin; btn1 = btn1_pin or the Pico's reset hold, so the power-up reset and the multiboot check
    wait for the Pico's settings
  * new ports for the Pico link and the DB9 ports, wired to acorn_tango_bridge
  * the core's SD card outputs go to the bridge (acorn_core_tf_*), which drives tf_cs/sclk/mosi: the Pico may use the
    card while the machine is held in reset
  * where upstream let go of one of those ports ('Z'), it now drives '1' (what the pull-up gave)
  * the bridge runs on the clock named by --clk (default sys_clk=27000000; the Beeb and Master's sys_clk is 135 MHz)
  * --core (Beeb, Master): the core's open-collector drive of the keyboard and mouse lines is taken out of the copied
    core (two drivers inside the FPGA); its separate ps2_kbd_*_o / ps2_mse_*_o outputs go to the bridge instead, which
    joins both ends. The mouse ports (ps2_mouse_*) become internal too: the bridge's PS/2 mouse is the AMX mouse's
  * and rtc.vhd next to it copies the co-processor setting into the CMOS RAM at the end of the reset (see patch_rtc)
  * --osd: the Pico's menu over the picture. The files from the HDMI encoder up to the core's top, innermost first: the
    encoder gets acorn_osd_mix in front of it, the others pass the overlay's signals on
  * --unlock (the cores of the full image): the machine chosen on the Pico decides whether the core hands over
  * the generics named by --off are switched off: per core, the external co-processor (PiTube on the VGA pins),
    I2S, SPDIF and anything else that drives the removed pins (the Electron's I2C on the audio pins)
"""
import os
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
        generic map (CLK_HZ => BRIDGE_HZ, SYNC_JS => BRIDGE_SYNC, LOCK_MACHINE => BRIDGE_LOCK, CORE_ID => G_CORE_ID)
        port map (
            clk            => BRIDGE_CLK,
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
HOST_PS2            js_clk         => js_clk,
            js_load_n      => js_load_n,
            js_data        => js_data,
            tf_cs          => tf_cs,
            tf_sclk        => tf_sclk,
            tf_mosi        => tf_mosi,
            tf_miso        => tf_miso,
            core_tf_cs     => acorn_core_tf_cs,
            core_tf_sclk   => acorn_core_tf_sclk,
            core_tf_mosi   => acorn_core_tf_mosi,
            osd            => acorn_osd,
            dbg            => acorn_dbg,
            spi_count      => acorn_spi_count
        );

"""


# diagnostic builds: a status line on the UART. b = bridge (5 kbd toggle, 4 'R' set, 3 status read, 2 interrupt
# to the Pico, 1 machine held in reset, 0 blink); the LEDs show the same bits; s = SPI bytes; c = core (7 powerup_reset_n,
# 6 hard_reset_n, 5 mem_ready, 3 phi2, 2 btn1)
DBG_UART = """
    acorn_dbg_uart : entity work.acorn_dbg_uart
        generic map (CLK_HZ => BRIDGE_HZ)
        port map (
            clk => BRIDGE_CLK,
            b   => "00" & acorn_dbg,
            s   => acorn_spi_count,
            c   => powerup_reset_n & hard_reset_n & mem_ready & '0' & CORE_PHI2 & btn1 & "00",
            tx  => uart_tx_pin
        );

"""


# the Electron's report x=: two checksums of the ROM area (what came from the flash, what memory holds), the ROM loader's self-check (6 bits: 20 = error, 1F = all good), then one instruction: address + 1,
# external memory address + 1 (00000 ROM, 40000 RAM; bits 17..14 = slot) and opcode. Taken about every 0.3 ms.
DBG_CPU = """
    process(clock_48)
    begin
        if rising_edge(clock_48) then
            acorn_cpu_t <= acorn_cpu_t + 1;
            if acorn_cpu_t = 0 then acorn_cpu_take <= '1'; end if;
            if trace_sync = '1' then
                acorn_cpu_now <= acorn_cpu_a & "0000" & '0' & ext_A & trace_data;
            elsif acorn_cpu_take = '1' then
                acorn_cpu_x    <= acorn_rom_sums & "00" & not monitor_leds & acorn_cpu_now;
                acorn_cpu_take <= '0';
            end if;
        end if;
    end process;

"""


def patch_refresh(mem):
    """Electron and Atom: no memory refresh while the ROMs are copied from the flash.

    The memory controller ignores a write that comes during a refresh. The refresh follows the processor clock, the copy
    starts whenever the Pico releases the reset, so on some starts (4 of 20 on the Electron) they collided and the ROMs in
    memory were damaged: a dead machine with a blank screen. The copy writes to every row it uses about every 0.35 ms,
    which refreshes them."""
    s = open(mem, encoding="latin-1", newline="").read()
    s, n = re.subn(r"(ctl_rfsh_i\s*<= core_rfsh_stb);", r"\1 and not i_bootstrap_busy;", s)
    if n != 1:
        sys.exit(f"{mem}: the refresh signal was not found")
    open(mem, "w", encoding="latin-1", newline="").write(s)


def patch_romcheck(mem, boot):
    """Diagnostic builds of the Electron: after the ROM copy, read the 256 KB back and keep a checksum of both sides."""
    def edit(p, reps):
        s = open(p, encoding="latin-1", newline="").read().replace("\r\n", "\n")
        for a, b in reps:
            if s.count(a) != 1:
                sys.exit(f"{p}: found {s.count(a)} times, not once: {a}")
            s = s.replace(a, b)
        open(p, "w", encoding="latin-1", newline="\n").write(s)
    edit(mem, [
        ("        rst_n             : in  std_logic;", "        acorn_sums        : out std_logic_vector(31 downto 0);\n        rst_n             : in  std_logic;"),
        ("                bootstrap_busy  => i_bootstrap_busy,", "                acorn_sums      => acorn_sums,\n                bootstrap_busy  => i_bootstrap_busy,"),
    ])
    pad = " " * 24
    edit(boot, [
        ("        bootstrap_busy  : out   std_logic;", "        bootstrap_busy  : out   std_logic;\n        acorn_sums      : out   std_logic_vector(31 downto 0);"),
        ("ZERO4, ZERO5, ZERO6, ZERO7\n", "ZERO4, ZERO5, ZERO6, ZERO7,\n            VER0, VER1, VER2, VER3, VER4, VER5, VER6, VER7, VERDONE\n"),
        ("signal bs_state : BS_STATE_TYPE := INIT;",
         "signal bs_state : BS_STATE_TYPE := INIT;\nsignal sum_w, sum_r : std_logic_vector(15 downto 0) := (others => '0');"),
        ("    bootstrap_busy      <= bs_busy;", "    bootstrap_busy      <= bs_busy;\n    acorn_sums          <= sum_w & sum_r;"),
        (pad + "when INIT =>\n", pad + "when INIT =>\n" + pad + "    sum_w <= (others => '0'); sum_r <= (others => '0');\n"),
        ("    bs_Din( 7 downto 0) <= flash_data;    -- place byte on SRAM data bus\n",
         "    bs_Din( 7 downto 0) <= flash_data;    -- place byte on SRAM data bus\n" + pad +
         "    if bs_A(18) = '0' then sum_w <= (sum_w(14 downto 0) & sum_w(15)) + flash_data; end if;\n"),
        ("                                bs_busy <= '0';                   -- indicate bootsrap is done\n", ""),
        ("                                bs_state <= FLASH7;               -- remain in this state until reset\n",
         "                                bs_A <= (others => '1');\n                                bs_state <= VER0;\n"),
        (pad + "when others =>                            -- catch all, never reached\n",
         pad + "when VER0 => bs_A <= bs_A + 1; bs_state <= VER1;\n" +
         pad + "when VER1 =>\n" +
         pad + "    if bs_A(18) = '1' then\n" +
         pad + "        bs_nOE <= '1'; bs_busy <= '0'; bs_state <= VERDONE;\n" +
         pad + "    else\n" +
         pad + "        bs_A_mapped <= user_rom_map(to_integer(unsigned(bs_A(17 downto 14))) * 4 + 3 downto to_integer(unsigned(bs_A(17 downto 14))) * 4);\n" +
         pad + "        bs_nOE <= '0'; bs_A_stb <= '1'; bs_state <= VER2;\n" +
         pad + "    end if;\n" +
         "".join(pad + f"when VER{i} => bs_state <= VER{i + 1};\n" for i in (2, 3, 4, 5)) +
         pad + "when VER6 => sum_r <= (sum_r(14 downto 0) & sum_r(15)) + SRAM_D_in; bs_state <= VER7;\n" +
         pad + "when VER7 => bs_state <= VER0;\n" +
         pad + "when VERDONE => bs_state <= VERDONE;\n" +
         pad + "when others =>                            -- catch all, never reached\n"),
    ])


def patch_bbc_core(path, debug=False):
    s = open(path, encoding="latin-1", newline="").read()
    for p in ("ps2_kbd_clk", "ps2_kbd_data", "ps2_mse_clk", "ps2_mse_data"):
        s, n = re.subn(rf"(\n\s*{p}\s*:\s*)inout", r"\1in   ", s)
        s, m = re.subn(rf"\n\s*{p}\s*<=\s*'0' when[^;]*;", "", s)
        if (n, m) != (1, 1):
            sys.exit(f"{path}: {p} port/driver found {n}/{m} times")
    if debug:   # the keyboard controller's state (init_state in keyboard.vhd: 8 = ready for keys, 10 = gave up)
        s, n = re.subn(r"(\n\s*)(ps2_kbd_clk\s*:\s*in )", r"\1acorn_dbg_kbd : out std_logic_vector(5 downto 0);\1\2", s)
        s, m = re.subn(r"(\n)(\s*-- Logic to swap the mouse and keyboard)", r"\1    acorn_dbg_kbd <= dbg_keyboard_state;\1\2", s)
        if (n, m) != (1, 1):
            sys.exit(f"{path}: debug port/driver place found {n}/{m} times")
    open(path, "w", encoding="latin-1", newline="").write(s)


OSD_PORTS = ["acorn_osd_clk  : in    std_logic;", "acorn_osd      : in    std_logic_vector(19 downto 0);"]
OSD_MAP = ["acorn_osd_clk => acorn_osd_clk,", "acorn_osd => acorn_osd,"]


def add_before(s, pattern, lines, path, count):
    """Put lines in front of every line that matches pattern (with the same indent); there must be count of them."""
    nl = "\r\n" if "\r\n" in s else "\n"
    s, n = re.subn(rf"(?mi)^([ \t]*)(?={pattern})", lambda m: "".join(m.group(1) + x + nl for x in lines) + m.group(1), s)
    if n != count:
        sys.exit(f"{path}: {pattern} found {n} times, not {count}")
    return s


def patch_osd(files):
    """The overlay: into the HDMI encoder's input, its signals passed down through the levels above."""
    enc, levels = files[0], files[1:]
    s = open(enc, encoding="latin-1", newline="").read()
    s = add_before(s, r"O_RED\s*:\s*out", OSD_PORTS, enc, 1)
    for c in "RGB":
        s, n = re.subn(rf"(delayLineIn\([^)]*\)\s*<=\s*)I_{c};", rf"\1acorn_{c.lower()};", s)
        if n != 1:
            sys.exit(f"{enc}: delay line input I_{c} found {n} times")
    s = add_before(s, r"signal\s+red\s*:", ["signal acorn_r, acorn_g, acorn_b : std_logic_vector(7 downto 0);"], enc, 1)
    # the Atom's picture is 640 x 480 (25.2 MHz), the others' 720 x 576 (27 MHz)
    s = add_before(s, r"FSA\s*:\s*process", [
        "acorn_osd_mix : entity work.acorn_osd_mix",
        "generic map (WIDTH => 640 + 80 * (FREQ / 27000000), HEIGHT => 480 + 96 * (FREQ / 27000000))",
        "port map (osd_clk => acorn_osd_clk, osd => acorn_osd, clk => I_CLK_PIXEL, blank => I_BLANK,",
        "   r_in => I_R, g_in => I_G, b_in => I_B, r_out => acorn_r, g_out => acorn_g, b_out => acorn_b);", ""], enc, 1)
    open(enc, "w", encoding="latin-1", newline="").write(s)
    for n, path in enumerate(levels):
        s = open(path, encoding="latin-1", newline="").read()
        s = add_before(s, r"tmds_r\s*:\s*out", OSD_PORTS, path, 1)
        if re.search(r"(?mi)^\s*component\s+hdmi\s+is", s):
            s = add_before(s, r"O_RED\s*:\s*out", OSD_PORTS, path, 1)
        s = add_before(s, r"O_RED\s*=>" if n == 0 else r"tmds_r\s*=>", OSD_MAP, path, 1)
        open(path, "w", encoding="latin-1", newline="").write(s)


def patch_rtc(path):
    """The CMOS RAM takes the co-processor setting from the jumpers in the first clocks after configuration, when the
    jumpers haven't been read in yet (all 0 = co-processor on), and never again. With the Dock its battery-backed RAM
    then overrides that; here nothing does. So wait in INIT for the whole power-up reset and copy it at the end.
    And at that point it wrote whole bytes (CMOS 10, 15, 16: screen mode, baud rate, boot option and more) from the
    Dock's DIP switches, all 0 here: that would undo the *CONFIGURE settings the Pico puts back (acorn_cmos.vhd). Now
    only the co-processor bits change (CMOS 15 bit 0 = the menu's Co-pro, CMOS 16 bit 2 = external tube, off), read,
    modified and written back."""
    s = open(path, encoding="latin-1", newline="").read()
    s, n = re.subn(r"if hard_reset_n = '0' and hard_reset_n_last = '1' then", "if hard_reset_n = '0' then", s)
    if n != 1:
        sys.exit(f"{path}: the CMOS init condition was found {n} times")
    s, n = re.subn(r"INIT, WRITE_10, WRITE_15, WRITE_16, RUNNING",
                   "INIT, READ_15, WAIT_15, WRITE_15, READ_16, WAIT_16, WRITE_16, RUNNING", s)
    if n != 1:
        sys.exit(f"{path}: the CMOS init states were found {n} times")
    s, n = re.subn(r"rtc_state <= WRITE_10;", "rtc_state <= READ_15;", s)
    i, j = s.find("                    -- Copy the screen mode"), s.find("                    when RUNNING =>")
    if n != 1 or i < 0 or j < i:
        sys.exit(f"{path}: the CMOS init writes were not found")
    s = s[:i] + """                    -- acorn-tango: only the co-processor bits, the rest as the Pico put it back (patch_top.py)
                    when READ_15 =>
                        porta_addr <= std_logic_vector(to_unsigned(29, 6));
                        rtc_state  <= WAIT_15;
                    when WAIT_15 =>
                        rtc_state  <= WRITE_15;
                    when WRITE_15 =>
                        porta_we   <= '1';
                        porta_din  <= '0' & porta_dout(7 downto 1) & copro_mode;
                        rtc_state  <= READ_16;
                    when READ_16 =>
                        porta_addr <= std_logic_vector(to_unsigned(30, 6));
                        rtc_state  <= WAIT_16;
                    when WAIT_16 =>
                        rtc_state  <= WRITE_16;
                    when WRITE_16 =>
                        porta_we   <= '1';
                        porta_din  <= '0' & porta_dout(7 downto 3) & copro_ext & porta_dout(1 downto 0);
                        rtc_state  <= RUNNING;

""" + s[j:]
    open(path, "w", encoding="latin-1", newline="").write(s)


def main(path, generics_off, debug_leds=False, clk="sys_clk=27000000", phi2="phi2", core=None, unlock=False, osd=()):
    internal = INTERNAL + (["ps2_mouse_clk", "ps2_mouse_data"] if core else [])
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
    for p in internal:
        m = re.search(rf"\n\s*{p}\s*:\s*(?:in|out|inout)\s+([^;\n]*?)\s*;[^\n]*", ports)
        if not m:
            sys.exit(f"port {p} not found")
        decls.append(f"    signal {p} : {m.group(1)};")
        ports = ports[:m.start()] + ports[m.end():]
    # the Dock's KeyConfig link must be on (low) for the multiboot check to follow the jumpers; here the pin is pulled up
    tail, n = re.subn(r"(btn3\s*=>\s*)key_conf", r"\1'0'", tail)
    if n != 1:
        sys.exit(f"multiboot's btn3 found {n} times")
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
    decls.append("    signal acorn_osd : std_logic_vector(19 downto 0);")
    # the core's card outputs: to the bridge, which shares the card with the Pico
    for p in ("tf_cs", "tf_sclk", "tf_mosi"):
        tail, n = re.subn(rf"(=>\s*){p}(\s*[,)])", rf"\1acorn_core_{p}\2", tail)
        if n != 1:
            sys.exit(f"{p} mapping found {n} times, not once")
        decls.append(f"    signal acorn_core_{p} : std_logic;")
    if osd:
        patch_osd(osd)
        tail = add_before(tail, r"tmds_r\s*=>", ["acorn_osd_clk => BRIDGE_CLK,".replace("BRIDGE_CLK", clk.split("=")[0]), OSD_MAP[1]], path, 1)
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
    for p in internal:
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
    if "core_rfsh_stb" in src:
        patch_refresh(os.path.join(os.path.dirname(path), "mem_tang_20k.vhd"))
    host = ""
    if core:
        patch_bbc_core(core, debug_leds)
        patch_rtc(os.path.join(os.path.dirname(core), "rtc.vhd"))
        src, n = re.subn(r"(\n\s*)ps2_kbd_data\s*=>\s*ps2_data,",
                         r"\g<0>\1ps2_kbd_clk_o   => ps2_host_clk,\1ps2_kbd_data_o  => ps2_host_data,", src)
        if n != 1:
            sys.exit("ps2_kbd_data mapping not found")
        src, n = re.subn(r"(\n\s*)ps2_mse_data\s*=>\s*ps2_mouse_data,",
                         r"\g<0>\1ps2_mse_clk_o   => ps2m_host_clk,\1ps2_mse_data_o  => ps2m_host_data,", src)
        if n != 1:
            sys.exit("ps2_mse_data mapping not found")
        src = src.replace("    signal acorn_machine_reset : std_logic;",
                          "    signal acorn_machine_reset : std_logic;\n    signal ps2_host_clk, ps2_host_data : std_logic;"
                          "\n    signal ps2m_host_clk, ps2m_host_data : std_logic;", 1)
        host = ("            ps2_host_clk   => ps2_host_clk,\n"
                "            ps2_host_data  => ps2_host_data,\n"
                "            ps2m_clk       => ps2_mouse_clk,\n"
                "            ps2m_data      => ps2_mouse_data,\n"
                "            ps2m_host_clk  => ps2m_host_clk,\n"
                "            ps2m_host_data => ps2m_host_data,\n")
    if core and debug_leds:
        # c= in the report: reset released, memory ready, then the 6 bits of the keyboard controller's state
        src = re.sub(r"(\n\s*)(ps2_kbd_clk\s*=>\s*ps2_clk,)", r"\1acorn_dbg_kbd => acorn_dbg_kbd,\1\2", src, count=1)
        src = src.replace("    signal ps2_host_clk,", "    signal acorn_dbg_kbd : std_logic_vector(5 downto 0);\n    signal ps2_host_clk,", 1)
        bridge, n = re.subn(r"c   => powerup_reset_n[^,]*,", "c   => hard_reset_n & mem_ready & acorn_dbg_kbd,", bridge)
        if n != 1:
            sys.exit("the report's c= field was not found")
    if debug_leds and "entity work.ElectronFpga_core" in src:
        bridge = bridge.replace("            tx  => uart_tx_pin", "            x   => acorn_cpu_x,\n            tx  => uart_tx_pin") + DBG_CPU
        src, n = re.subn(r"(\n\s*)(trace_sync\s*=>\s*trace_sync,)", r"\1cpu_addr => acorn_cpu_a,\1\2", src)
        src, m = re.subn(r"(    signal acorn_machine_reset : std_logic;\n)", r"\1    signal acorn_cpu_a : std_logic_vector(15 downto 0);\n"
                         r"    signal acorn_cpu_now : std_logic_vector(47 downto 0);\n    signal acorn_cpu_x : std_logic_vector(87 downto 0);\n    signal acorn_rom_sums : std_logic_vector(31 downto 0);\n"
                         r"    signal acorn_cpu_t : unsigned(13 downto 0) := (others => '0');\n    signal acorn_cpu_take : std_logic := '0';\n", src)
        src, k = re.subn(r"(\n\s*)(READY\s*=>\s*mem_ready,)", r"\1acorn_sums     => acorn_rom_sums,\1\2", src)
        if (n, m, k) != (1, 1, 1):
            sys.exit("the Electron's processor signals were not found")
        patch_romcheck(os.path.join(os.path.dirname(path), "mem_tang_20k.vhd"),
                       os.path.join(os.path.dirname(osd[-1]), "bootstrap", "bootstrap.vhd"))
    bridge = bridge.replace("HOST_PS2", host)
    if "signal rtc_mgmt_we " in src and "IncludeAnalogJS" in generics_off:
        # only the analogue joystick's I2C block drove these (the Dock's battery-backed CMOS RAM): now the bridge does,
        # for the Pico, which keeps the CMOS in its flash (acorn_cmos.vhd)
        bridge, n = re.subn(r"(\n\s*)(js_clk\s*=>\s*js_clk,)",
                            r"\1cmos_we        => rtc_mgmt_we,\1cmos_addr      => rtc_mgmt_addr,"
                            r"\1cmos_din       => rtc_mgmt_din,\1cmos_dout      => rtc_mgmt_dout,\1\2", bridge)
        if n != 1:
            sys.exit("the bridge's js_clk mapping was not found")
    clk_name, clk_hz = clk.split("=")
    bridge = bridge.replace("BRIDGE_CLK", clk_name).replace("BRIDGE_HZ", clk_hz).replace("CORE_PHI2", phi2)
    bridge = bridge.replace("BRIDGE_LOCK", "false" if unlock else "true")
    bridge = bridge.replace("BRIDGE_SYNC", "true" if core else "false")
    k = src.rindex("\nend architecture")
    src = src[:k] + "\n" + bridge + src[k + 1:]

    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print(f"patched {path}: {len(internal)} ports made internal, bridge added")


if __name__ == "__main__":
    args = sys.argv[1:]
    off = args[args.index("--off") + 1].split(",") if "--off" in args else []
    opt = lambda name, default: args[args.index(name) + 1] if name in args else default
    main(args[0], off, "--debug-leds" in args, opt("--clk", "sys_clk=27000000"), opt("--phi2", "phi2"), opt("--core", None), "--unlock" in args,
         [f for f in opt("--osd", "").split(",") if f])
