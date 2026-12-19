-- acorn_tango_bridge.vhd: what the Pico 2 W does in place of the TangNano20K Dock (docs/design.md section 3).
--
-- Inserted into a copy of an upstream multiboot top level by fpga/patch_top.py, which turns the Dock-facing ports
-- (PS/2 keyboard, 74LV165 chain, ...) into internal signals of the same names and connects them here, so the
-- upstream code (and its SDRAM inference, which breaks under an extra level of hierarchy) is unchanged.
--   * the FPGA-Companion SPI link to the Pico (pins 41, 42, 54, 56 + IRQ 51): system control and HID targets
--   * keyboard: the Pico's PS/2 Set-2 bytes are replayed into the core's PS/2 keyboard input
--   * joysticks + config jumpers: an emulated 74LV165 chain feeds the core's shift register input; joystick 1 =
--     the Pico's first pad OR DB9 port A, joystick 2 = second pad OR DB9 port B; jumpers come from the Pico's menu
--   * machine_reset holds the core in power-up reset until the Pico has sent its settings ('R' released), so the
--     multiboot check sees the right jumpers.

library ieee;
use ieee.std_logic_1164.all;

entity acorn_tango_bridge is
    generic (
        CLK_HZ  : integer := 27_000_000;
        CORE_ID : integer := 0
    );
    port (
        clk            : in  std_logic;

        -- Pico 2 W
        companion_ss   : in  std_logic;
        companion_clk  : in  std_logic;
        companion_din  : in  std_logic;
        companion_dout : out std_logic;
        companion_intn : out std_logic;

        -- the shield's DB9 ports (active low)
        joya           : in  std_logic_vector(5 downto 0);
        joyb           : in  std_logic_vector(5 downto 0);

        -- the Tang's buttons, reported to the Pico
        buttons        : in  std_logic_vector(1 downto 0);

        -- to the core
        machine_reset  : out std_logic;
        ps2_clk        : out std_logic;
        ps2_data       : out std_logic;
        js_clk         : in  std_logic;
        js_load_n      : in  std_logic;
        js_data        : out std_logic
    );
end entity;

architecture rtl of acorn_tango_bridge is
    signal sys_strobe, hid_strobe, spi_start : std_logic;
    signal spi_data, sys_dout, hid_dout      : std_logic_vector(7 downto 0);

    signal jumper        : std_logic_vector(7 downto 0);
    signal pico_leds     : std_logic_vector(1 downto 0);

    signal kbd_byte      : std_logic_vector(7 downto 0);
    signal kbd_valid     : std_logic;
    signal kbd_take      : std_logic;

    signal joy0, joy1    : std_logic_vector(7 downto 0);
    signal joya_s, joyb_s: std_logic_vector(5 downto 0) := (others => '1');
    signal db9a, db9b    : std_logic_vector(5 downto 0);   -- Pico bit order, 1 = pressed
    signal pad1, pad2    : std_logic_vector(4 downto 0);   -- 1 = pressed
    signal acorn_js1     : std_logic_vector(4 downto 0);   -- active low: fire right left down up
    signal acorn_js2     : std_logic_vector(4 downto 0);
    signal sr_img        : std_logic_vector(16 downto 0);
begin

    spi : entity work.acorn_spi_slave
        port map (
            clk        => clk,
            spi_ss     => companion_ss,
            spi_clk    => companion_clk,
            spi_din    => companion_din,
            spi_dout   => companion_dout,
            sys_strobe => sys_strobe,
            hid_strobe => hid_strobe,
            start      => spi_start,
            dout       => spi_data,
            sys_din    => sys_dout,
            hid_din    => hid_dout
        );

    sysctrl : entity work.acorn_sysctrl
        generic map (CLK_HZ => CLK_HZ, CORE_ID => CORE_ID, LOCK_MACHINE => true)
        port map (
            clk            => clk,
            data_in_strobe => sys_strobe,
            data_in_start  => spi_start,
            data_in        => spi_data,
            data_out       => sys_dout,
            int_out_n      => companion_intn,
            buttons        => buttons,
            leds           => pico_leds,
            machine_reset  => machine_reset,
            jumper         => jumper
        );

    hid : entity work.acorn_hid
        port map (
            clk            => clk,
            data_in_strobe => hid_strobe,
            data_in_start  => spi_start,
            data_in        => spi_data,
            data_out       => hid_dout,
            db9_a          => db9a,
            kbd_byte       => kbd_byte,
            kbd_valid      => kbd_valid,
            kbd_take       => kbd_take,
            joystick0      => joy0,
            joystick1      => joy1
        );

    kbd : entity work.ps2_dev_tx
        generic map (CLK_HZ => CLK_HZ)
        port map (
            clk      => clk,
            byte     => kbd_byte,
            valid    => kbd_valid,
            take     => kbd_take,
            ps2_clk  => ps2_clk,
            ps2_data => ps2_data
        );

    -- joysticks: DB9 pins synchronised, then in the Pico's bit order (as NanoMig's top.sv):
    -- fire2 fire up down left right, 1 = pressed
    process(clk)
    begin
        if rising_edge(clk) then
            joya_s <= joya;
            joyb_s <= joyb;
        end if;
    end process;

    db9a <= not (joya_s(5) & joya_s(0) & joya_s(2) & joya_s(1) & joya_s(4) & joya_s(3));
    db9b <= not (joyb_s(5) & joyb_s(0) & joyb_s(2) & joyb_s(1) & joyb_s(4) & joyb_s(3));

    pad1 <= joy0(4 downto 0) or db9a(4 downto 0);
    pad2 <= joy1(4 downto 0) or db9b(4 downto 0);

    -- the cores' joystick bits: 4 fire, 3 right, 2 left, 1 down, 0 up; active low
    acorn_js1 <= not (pad1(4) & pad1(0) & pad1(1) & pad1(2) & pad1(3));
    acorn_js2 <= not (pad2(4) & pad2(0) & pad2(1) & pad2(2) & pad2(3));

    sr_img <= jumper(2 downto 0) & acorn_js1 & jumper(5 downto 3) & acorn_js2 & '0';

    sr : entity work.sr165_emu
        port map (
            js_clk    => js_clk,
            js_load_n => js_load_n,
            js_data   => js_data,
            img       => sr_img
        );

end architecture;
