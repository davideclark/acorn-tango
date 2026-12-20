-- acorn_osd.vhd: the Pico's menu (128x64, one bit per pixel) over the HDMI picture.
--
-- acorn_osd_spi (in the bridge) takes the FPGA-Companion OSD target (SPI target 2): command 1 = show/hide, command 2 =
-- tile address (page * 16 + column / 8), then picture bytes, each one column of 8 pixels, top pixel in bit 0.
-- acorn_osd_mix sits in front of the HDMI encoder (patched into a copy of upstream's hdmi.vhd, the same file in all
-- four cores). It finds the place on the screen from the blanking alone, so it needs to know nothing about the core.
-- The two are joined by a bundle that passes through the core: 19 = show, 18 = write, 17..8 = address, 7..0 = data.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_osd_spi is
    port (
        clk            : in  std_logic;
        data_in_strobe : in  std_logic;
        data_in_start  : in  std_logic;
        data_in        : in  std_logic_vector(7 downto 0);
        osd            : out std_logic_vector(19 downto 0)
    );
end entity;

architecture rtl of acorn_osd_spi is
    signal command : std_logic_vector(7 downto 0) := (others => '0');
    signal first   : std_logic := '0';
    signal show    : std_logic := '0';
    signal we      : std_logic := '0';
    signal nxt     : unsigned(9 downto 0) := (others => '0');
    signal addr    : unsigned(9 downto 0) := (others => '0');
    signal data    : std_logic_vector(7 downto 0) := (others => '0');
begin

    osd <= show & we & std_logic_vector(addr) & data;

    process(clk)
    begin
        if rising_edge(clk) then
            we <= '0';
            if data_in_strobe = '1' then
                first <= data_in_start;         -- the byte after the command byte is its parameter
                if data_in_start = '1' then
                    command <= data_in;
                elsif command = x"01" then
                    if first = '1' then show <= data_in(0); end if;
                elsif command = x"02" then
                    if first = '1' then
                        nxt <= unsigned(data_in(6 downto 0)) & "000";
                    else
                        addr <= nxt;
                        data <= data_in;
                        we   <= '1';
                        nxt  <= nxt + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture;


library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_osd_mix is
    generic (
        WIDTH  : integer := 720;    -- visible pixels and lines
        HEIGHT : integer := 576
    );
    port (
        osd_clk : in  std_logic;
        osd     : in  std_logic_vector(19 downto 0);

        clk     : in  std_logic;    -- pixel clock
        blank   : in  std_logic;
        r_in    : in  std_logic_vector(7 downto 0);
        g_in    : in  std_logic_vector(7 downto 0);
        b_in    : in  std_logic_vector(7 downto 0);
        r_out   : out std_logic_vector(7 downto 0);
        g_out   : out std_logic_vector(7 downto 0);
        b_out   : out std_logic_vector(7 downto 0)
    );
end entity;

architecture rtl of acorn_osd_mix is
    -- every menu pixel is 4 x 4 screen pixels, with a border of 8 around it
    constant X0     : integer := (WIDTH - 512) / 2;
    constant Y0     : integer := (HEIGHT - 256) / 2;
    constant BORDER : integer := 8;
    constant AHEAD  : integer := 3;     -- clocks from hx to the registered pixel
    constant VBLANK : integer := 2000;  -- blank for longer than two lines: a new picture follows

    type ram_t is array (0 to 1023) of std_logic_vector(7 downto 0);
    signal ram : ram_t;
    attribute syn_ramstyle : string;
    attribute syn_ramstyle of ram : signal is "block_ram";

    signal show      : std_logic_vector(1 downto 0) := "00";
    signal hx        : unsigned(9 downto 0) := (others => '0');
    signal hy        : unsigned(9 downto 0) := (others => '0');
    signal blank_cnt : integer range 0 to VBLANK := 0;
    signal blank_d   : std_logic := '1';

    signal rd_addr   : std_logic_vector(9 downto 0) := (others => '0');
    signal rd_data   : std_logic_vector(7 downto 0) := (others => '0');
    signal bit1, bit2: unsigned(2 downto 0) := (others => '0');
    signal win1, win2, win3 : std_logic := '0';     -- in the box
    signal txt1, txt2, txt3 : std_logic := '0';     -- in the 128 x 64 picture; txt3: a lit pixel
begin

    process(osd_clk)
    begin
        if rising_edge(osd_clk) then
            if osd(18) = '1' then
                ram(to_integer(unsigned(osd(17 downto 8)))) <= osd(7 downto 0);
            end if;
        end if;
    end process;

    process(clk)
    begin
        if rising_edge(clk) then
            rd_data <= ram(to_integer(unsigned(rd_addr)));
        end if;
    end process;

    process(clk)
        variable x, y : integer range -1024 to 2047;
        variable ux   : unsigned(9 downto 0);
        variable uy   : unsigned(9 downto 0);
    begin
        if rising_edge(clk) then
            -- hx = the number of the pixel at the input (0 while blank), hy = the number of the line
            blank_d <= blank;
            if blank = '1' then
                hx <= (others => '0');
                if blank_cnt /= VBLANK then
                    blank_cnt <= blank_cnt + 1;
                else
                    hy <= (others => '0');
                end if;
                if blank_d = '0' then
                    hy <= hy + 1;
                end if;
            else
                hx        <= hx + 1;
                blank_cnt <= 0;
            end if;

            if hy = 0 then
                show <= show(0) & osd(19);      -- shown or hidden between pictures
            end if;

            x := to_integer(hx) + AHEAD - X0;
            y := to_integer(hy) - Y0;
            win1 <= '0';
            txt1 <= '0';
            if x >= -BORDER and x < 512 + BORDER and y >= -BORDER and y < 256 + BORDER then win1 <= '1'; end if;
            if x >= 0 and x < 512 and y >= 0 and y < 256 then txt1 <= '1'; end if;
            ux := to_unsigned(x mod 1024, 10);
            uy := to_unsigned(y mod 1024, 10);
            rd_addr <= std_logic_vector(uy(7 downto 5)) & std_logic_vector(ux(8 downto 2));
            bit1    <= uy(4 downto 2);

            win2 <= win1;
            txt2 <= txt1;
            bit2 <= bit1;

            win3 <= win2 and show(1);
            txt3 <= txt2 and rd_data(to_integer(bit2));
        end if;
    end process;

    -- white on dark blue
    r_out <= r_in when win3 = '0' else x"FF" when txt3 = '1' else x"00";
    g_out <= g_in when win3 = '0' else x"FF" when txt3 = '1' else x"00";
    b_out <= b_in when win3 = '0' else x"FF" when txt3 = '1' else x"60";

end architecture;
