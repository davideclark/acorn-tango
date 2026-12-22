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
--   * SD card: the core's card lines pass through here; while the machine is held in reset the Pico may use the card
--     (acorn_sdc.vhd, FPGA-Companion's SDC target), e.g. to read its ini files and BEEB.MMB's catalogue.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_tango_bridge is
    generic (
        CLK_HZ  : integer := 27_000_000;
        SYNC_JS : boolean := false;   -- see sr165_emu.vhd
        LOCK_MACHINE : boolean := true;   -- see acorn_sysctrl.vhd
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
        ps2_host_clk   : in  std_logic := '1';   -- what the core pulls low (Beeb, Master: they talk to the keyboard)
        ps2_host_data  : in  std_logic := '1';
        -- the PS/2 mouse (Beeb, Master: the AMX mouse on the user port), from the Pico's mouse reports
        ps2m_clk       : out std_logic;
        ps2m_data      : out std_logic;
        ps2m_host_clk  : in  std_logic := '1';
        ps2m_host_data : in  std_logic := '1';
        -- the Master's CMOS RAM (rtc.vhd's second port), kept by the Pico: acorn_cmos.vhd
        cmos_we        : out std_logic;
        cmos_addr      : out std_logic_vector(5 downto 0);
        cmos_din       : out std_logic_vector(8 downto 0);
        cmos_dout      : in  std_logic_vector(8 downto 0) := (others => '0');
        js_clk         : in  std_logic;
        js_load_n      : in  std_logic;
        js_data        : out std_logic;

        -- SD card: the pins, and the core's side
        tf_cs          : out std_logic;
        tf_sclk        : out std_logic;
        tf_mosi        : out std_logic;
        tf_miso        : in  std_logic;
        core_tf_cs     : in  std_logic;
        core_tf_sclk   : in  std_logic;
        core_tf_mosi   : in  std_logic;

        -- the Pico's menu for the overlay (acorn_osd.vhd), synchronous to clk
        osd            : out std_logic_vector(19 downto 0);

        -- state for the LEDs in a diagnostic build (1 = on): 5 keyboard byte toggle, 4 'R' set, 3 status read,
        -- 2 interrupt to the Pico, 1 machine held in reset, 0 blinks once a second (this build is running)
        dbg            : out std_logic_vector(5 downto 0);
        spi_count      : out std_logic_vector(7 downto 0)    -- SPI bytes received (diagnostics)
    );
end entity;

architecture rtl of acorn_tango_bridge is
    signal sys_strobe, hid_strobe, osd_strobe, spi_start : std_logic;
    signal spi_data, sys_dout, hid_dout      : std_logic_vector(7 downto 0);
    signal mouse_btn     : std_logic_vector(2 downto 0);
    signal mouse_dx, mouse_dy : std_logic_vector(7 downto 0);
    signal mouse_stb     : std_logic;
    signal sdc_strobe    : std_logic;
    signal cmos_strobe   : std_logic;
    signal cmos_reply    : std_logic_vector(7 downto 0);
    signal sdc_dout      : std_logic_vector(7 downto 0);
    signal sdc_own       : std_logic;
    signal sdc_cs, sdc_sclk, sdc_mosi : std_logic;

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
    signal sys_dbg       : std_logic_vector(1 downto 0);
    signal int_n         : std_logic;
    signal reset_i       : std_logic;
    signal seen_spi      : std_logic := '0';
    signal kbd_toggle    : std_logic := '0';
    signal spi_cnt       : unsigned(7 downto 0) := (others => '0');
    signal blink_cnt     : integer range 0 to CLK_HZ - 1 := 0;
    signal blink         : std_logic := '0';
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
            osd_strobe => osd_strobe,
            sdc_strobe => sdc_strobe,
            start      => spi_start,
            dout       => spi_data,
            sys_din    => sys_dout,
            hid_din    => hid_dout,
            sdc_din    => sdc_dout,
            cmos_strobe => cmos_strobe,
            cmos_din   => cmos_reply
        );

    cmos : entity work.acorn_cmos
        port map (
            clk            => clk,
            data_in_strobe => cmos_strobe,
            data_in_start  => spi_start,
            data_in        => spi_data,
            data_out       => cmos_reply,
            mgmt_we        => cmos_we,
            mgmt_addr      => cmos_addr,
            mgmt_din       => cmos_din,
            mgmt_dout      => cmos_dout
        );

    sdc : entity work.acorn_sdc
        generic map (CLK_HZ => CLK_HZ)
        port map (
            clk            => clk,
            data_in_strobe => sdc_strobe,
            data_in_start  => spi_start,
            data_in        => spi_data,
            data_out       => sdc_dout,
            own_req        => reset_i,
            card_own       => sdc_own,
            sd_cs          => sdc_cs,
            sd_sclk        => sdc_sclk,
            sd_mosi        => sdc_mosi,
            sd_miso        => tf_miso
        );

    tf_cs   <= sdc_cs   when sdc_own = '1' else core_tf_cs;
    tf_sclk <= sdc_sclk when sdc_own = '1' else core_tf_sclk;
    tf_mosi <= sdc_mosi when sdc_own = '1' else core_tf_mosi;

    sysctrl : entity work.acorn_sysctrl
        generic map (CLK_HZ => CLK_HZ, CORE_ID => CORE_ID, LOCK_MACHINE => LOCK_MACHINE)
        port map (
            clk            => clk,
            data_in_strobe => sys_strobe,
            data_in_start  => spi_start,
            data_in        => spi_data,
            data_out       => sys_dout,
            int_out_n      => int_n,
            buttons        => buttons,
            leds           => pico_leds,
            machine_reset  => reset_i,
            jumper         => jumper,
            dbg            => sys_dbg
        );

    companion_intn <= int_n;
    machine_reset  <= reset_i;

    process(clk)
    begin
        if rising_edge(clk) then
            if sys_strobe = '1' or hid_strobe = '1' then seen_spi <= '1'; end if;
            if blink_cnt = CLK_HZ / 2 - 1 then
                blink_cnt <= 0;
                blink     <= not blink;
            else
                blink_cnt <= blink_cnt + 1;
            end if;
            if sys_strobe = '1' or hid_strobe = '1' then spi_cnt <= spi_cnt + 1; end if;
            if kbd_take = '1' then kbd_toggle <= not kbd_toggle; end if;
        end if;
    end process;

    spi_count <= std_logic_vector(spi_cnt);
    dbg <= kbd_toggle & sys_dbg(1) & sys_dbg(0) & (not int_n) & reset_i & blink;

    osd_spi : entity work.acorn_osd_spi
        port map (
            clk            => clk,
            data_in_strobe => osd_strobe,
            data_in_start  => spi_start,
            data_in        => spi_data,
            osd            => osd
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
            mouse_btn      => mouse_btn,
            mouse_dx       => mouse_dx,
            mouse_dy       => mouse_dy,
            mouse_stb      => mouse_stb,
            joystick0      => joy0,
            joystick1      => joy1
        );

    mouse : entity work.acorn_mouse
        generic map (CLK_HZ => CLK_HZ)
        port map (
            clk       => clk,
            btn       => mouse_btn,
            dx        => mouse_dx,
            dy        => mouse_dy,
            stb       => mouse_stb,
            host_clk  => ps2m_host_clk,
            host_data => ps2m_host_data,
            ps2_clk   => ps2m_clk,
            ps2_data  => ps2m_data
        );

    kbd : entity work.ps2_dev
        generic map (CLK_HZ => CLK_HZ)
        port map (
            clk      => clk,
            byte     => kbd_byte,
            valid    => kbd_valid,
            take     => kbd_take,
            host_clk  => ps2_host_clk,
            host_data => ps2_host_data,
            ps2_clk  => ps2_clk,
            ps2_data => ps2_data,
            enabled  => open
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
        generic map (SYNC_JS => SYNC_JS)
        port map (
            clk       => clk,
            js_clk    => js_clk,
            js_load_n => js_load_n,
            js_data   => js_data,
            img       => sr_img
        );

end architecture;
