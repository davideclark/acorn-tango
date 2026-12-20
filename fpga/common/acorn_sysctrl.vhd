-- acorn_sysctrl.vhd: the system control target (SPI target 0) of the FPGA-Companion link, for acorn-tango.
--
-- Same commands and reply timing as MiSTle's sysctrl.v (NanoMig), with the Amiga settings replaced by the Dock's
-- config jumpers:
--   CMD 0  status: 5C 42 (marker), 00 (core id: generic, the menu comes from the core)
--   CMD 1  two LEDs (kept, not shown)          CMD 2  RGB colour (ignored)
--   CMD 3  buttons S1/S2                       CMD 4  set value: id, value (see below)
--   CMD 5  interrupt ack/status                CMD 6  interrupt source (bit 0 = cold boot)
--   CMD 8  read the menu XML (acorn_menu_rom)  others: ignored
-- Values (letters as in fpga/common/acorn_menu.xml):
--   R  hold the machine in reset (1) or run (0)
--   M  machine: 0 BBC Micro, 1 BBC Master, 2 Electron, 3 Atom   -> jumper(1:0) = M xor "11" (unless LOCK_MACHINE)
--   C  co-processor off (0) / on (1)                             -> jumper(2) = not C
--   H  video HDMI (0) / DVI (1)                                  -> jumper(4) = not H
-- The jumpers are active low ("on" = 0), like the Dock's links. jumper(3) (internal/external co-pro or VGA format)
-- and jumper(5) (UART to the debugger) stay off: there is no PiTube, VGA or debugger on this board.
--
-- After configuration the machine is held in reset and the cold boot interrupt is raised, so the Pico sends its
-- settings first and then releases it (its "ready" action). Without a Pico the reset is released after about 3 s
-- with the defaults (BBC Micro, co-pro off, HDMI); a hold from the Pico (R=1) also ends 3 s after it was sent.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.acorn_menu_rom_pack.all;

entity acorn_sysctrl is
    generic (
        CLK_HZ       : integer := 27_000_000;
        CORE_ID      : integer := 0;        -- this core's place in the multiboot chain
        LOCK_MACHINE : boolean := true      -- test builds: the jumpers always pick this core (see below)
    );
    port (
        clk            : in  std_logic;
        data_in_strobe : in  std_logic;
        data_in_start  : in  std_logic;
        data_in        : in  std_logic_vector(7 downto 0);
        data_out       : out std_logic_vector(7 downto 0);

        int_out_n      : out std_logic;
        buttons        : in  std_logic_vector(1 downto 0);

        leds           : out std_logic_vector(1 downto 0);
        machine_reset  : out std_logic;   -- hold the machine in its power-up reset
        jumper         : out std_logic_vector(7 downto 0);
        dbg            : out std_logic_vector(1 downto 0)    -- sticky: status read, 'R' set
    );
end entity;

architecture rtl of acorn_sysctrl is
    constant RESET_TIMEOUT : integer := 6 * CLK_HZ;   -- 6 s: the Pico needs about 3 s to start (2 s of it waiting for the SD card)

    signal state       : unsigned(3 downto 0) := (others => '0');
    signal command     : std_logic_vector(7 downto 0) := (others => '0');
    signal id          : std_logic_vector(7 downto 0) := (others => '0');
    signal dout        : std_logic_vector(7 downto 0) := (others => '0');

    signal coldboot    : std_logic := '1';
    signal sys_int     : std_logic := '1';
    signal int_ack     : std_logic_vector(7 downto 0) := (others => '0');

    signal main_reset  : std_logic := '1';
    signal timeout     : integer range 0 to RESET_TIMEOUT := RESET_TIMEOUT;

    signal rom_addr    : unsigned(12 downto 0) := (others => '0');
    signal rom_data    : std_logic_vector(7 downto 0) := (others => '0');

    signal val_machine : std_logic_vector(1 downto 0) := std_logic_vector(to_unsigned(CORE_ID mod 4, 2));   -- stay here until told otherwise
    signal machine     : std_logic_vector(1 downto 0);
    signal val_copro   : std_logic := '0';
    signal val_dvi     : std_logic := '0';
    signal leds_r      : std_logic_vector(1 downto 0) := "00";
    signal seen_status : std_logic := '0';
    signal seen_r      : std_logic := '0';
begin

    int_out_n     <= '0' when sys_int = '1' else '1';
    machine_reset <= main_reset;
    data_out      <= dout;
    leds          <= leds_r;
    dbg           <= seen_r & seen_status;

    -- Test builds (--slot0): the other cores in flash may be release builds, which drive the Pico's pins. So the jumpers
    -- always pick the running core, and the multiboot check never hands over to them.
    machine <= std_logic_vector(to_unsigned(CORE_ID mod 4, 2)) when LOCK_MACHINE else val_machine;
    jumper  <= "11" & '1' & (not val_dvi) & '1' & (not val_copro) & (machine xor "11");

    -- the menu ROM, read one byte per strobe (registered: it has a whole SPI byte to settle)
    process(clk)
    begin
        if rising_edge(clk) then
            if rom_addr < MENU_ROM_LEN then
                rom_data <= MENU_ROM(to_integer(rom_addr));
            else
                rom_data <= x"00";   -- the XML ends with a zero byte
            end if;
        end if;
    end process;

    process(clk)
    begin
        if rising_edge(clk) then
            -- release the reset on our own if no Pico has spoken up
            if timeout /= 0 then
                timeout <= timeout - 1;
                if timeout = 1 then
                    main_reset <= '0';
                end if;
            end if;

            int_ack <= (others => '0');
            if int_ack(0) = '1' then
                sys_int <= '0';
            end if;

            if data_in_strobe = '1' then
                if data_in_start = '1' then
                    state    <= (others => '0');
                    command  <= data_in;
                    rom_addr <= (others => '0');
                    dout     <= x"00";
                else
                    if state /= 15 then
                        state <= state + 1;
                    end if;

                    case command is
                        when x"00" =>   -- status
                            if state = 0 then dout <= x"5C"; seen_status <= '1'; end if;
                            if state = 1 then dout <= x"42"; end if;
                            if state = 2 then dout <= x"00"; end if;
                            if state = 4 then    -- acorn-tango: which core this is, + 8 = it never hands over
                                dout <= x"A" & '0' & std_logic_vector(to_unsigned(CORE_ID mod 4, 3));
                                if LOCK_MACHINE then dout(3) <= '1'; end if;
                            end if;

                        when x"01" =>   -- leds
                            if state = 0 then leds_r <= data_in(1 downto 0); end if;

                        when x"03" =>   -- buttons
                            dout <= "000000" & buttons;

                        when x"04" =>   -- set value
                            if state = 0 then id <= data_in; end if;
                            if state = 1 then
                                if id = x"52" then            -- 'R'
                                    main_reset <= data_in(0);
                                    seen_r     <= '1';
                                    -- a hold lasts until R=0, but at most RESET_TIMEOUT: the firmware sends R=0
                                    -- only at the end of its start-up, which may not finish (no SD through the
                                    -- FPGA yet), and the machine must start anyway
                                    if data_in(0) = '1' then
                                        timeout <= RESET_TIMEOUT;
                                    else
                                        timeout <= 0;
                                    end if;
                                end if;
                                if id = x"4D" then val_machine <= data_in(1 downto 0); end if;   -- 'M'
                                if id = x"43" then val_copro   <= data_in(0); end if;            -- 'C'
                                if id = x"48" then val_dvi     <= data_in(0); end if;            -- 'H'
                            end if;

                        when x"05" =>   -- interrupt control
                            if state = 0 then int_ack <= data_in; end if;
                            dout <= "0000000" & sys_int;

                        when x"06" =>   -- interrupt source: bit 0 = cold boot
                            dout <= "0000000" & coldboot;
                            if state = 0 then coldboot <= '0'; end if;

                        when x"08" =>   -- menu XML
                            dout     <= rom_data;
                            rom_addr <= rom_addr + 1;

                        when others =>
                            null;
                    end case;
                end if;
            end if;
        end if;
    end process;

end architecture;
