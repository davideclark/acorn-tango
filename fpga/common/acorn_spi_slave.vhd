-- acorn_spi_slave.vhd: the FPGA end of the FPGA-Companion (MiSTle) SPI link, for acorn-tango.
--
-- Behaves like MiSTle's mcu_spi.v (written afresh here): SPI mode 1 (CPOL 0, CPHA 1), MSB first. The Pico (master,
-- 20 MHz, one byte at a time with gaps between) sets MOSI on the rising edge and samples on the falling edge; we sample
-- on the falling edge and shift the reply out on the rising edge. The first byte of a transfer picks the target
-- (0 = system control, 1 = HID, 2 = OSD, 3 = SD card); every later byte is handed to that target with a strobe in the clk domain, and
-- "start" marks the second byte (the command). Replies come from the target's data_out, one byte behind.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_spi_slave is
    port (
        clk         : in  std_logic;
        spi_ss      : in  std_logic;   -- active low
        spi_clk     : in  std_logic;
        spi_din     : in  std_logic;   -- MOSI
        spi_dout    : out std_logic;   -- MISO

        sys_strobe  : out std_logic;
        hid_strobe  : out std_logic;
        osd_strobe  : out std_logic;
        sdc_strobe  : out std_logic;
        start       : out std_logic;
        dout        : out std_logic_vector(7 downto 0);
        sys_din     : in  std_logic_vector(7 downto 0);
        hid_din     : in  std_logic_vector(7 downto 0);
        sdc_din     : in  std_logic_vector(7 downto 0) := x"00";
        cmos_strobe : out std_logic;                                    -- target 0x41: acorn_cmos.vhd
        cmos_din    : in  std_logic_vector(7 downto 0) := x"00"
    );
end entity;

architecture rtl of acorn_spi_slave is
    -- SPI clock domain
    signal bit_cnt    : unsigned(2 downto 0) := (others => '0');
    signal sr_in      : std_logic_vector(6 downto 0) := (others => '0');
    signal byte_in    : std_logic_vector(7 downto 0) := (others => '0');
    signal byte_ready : std_logic := '0';
    signal byte_cnt   : unsigned(3 downto 0) := (others => '0');   -- bytes so far in this transfer
    signal byte_idx   : unsigned(3 downto 0) := (others => '0');   -- position of byte_in in its transfer

    -- clk domain
    signal ready_sync : std_logic_vector(2 downto 0) := (others => '0');
    signal target     : std_logic_vector(7 downto 0) := (others => '1');
    signal strobe     : std_logic := '0';
    signal start_r    : std_logic := '0';
    signal data       : std_logic_vector(7 downto 0) := (others => '0');
    signal reply      : std_logic_vector(7 downto 0);
begin

    -- receive on the falling edge of the SPI clock. Bytes are counted here, cleared directly by chip select, so a
    -- short gap between two transfers (shorter than a clk period) can't merge them
    process(spi_clk, spi_ss)
    begin
        if spi_ss = '1' then
            bit_cnt  <= (others => '0');
            byte_cnt <= (others => '0');
        elsif falling_edge(spi_clk) then
            bit_cnt <= bit_cnt + 1;
            sr_in   <= sr_in(5 downto 0) & spi_din;
            if bit_cnt = 7 then
                byte_in    <= sr_in & spi_din;
                byte_idx   <= byte_cnt;
                byte_ready <= '1';
                if byte_cnt /= 15 then
                    byte_cnt <= byte_cnt + 1;
                end if;
            end if;
            -- cleared half way through the next byte: the clk side sees a clean pulse
            if bit_cnt = 3 then
                byte_ready <= '0';
            end if;
        end if;
    end process;

    -- bring each byte into the clk domain (byte_in and byte_idx are stable for a whole byte after byte_ready rises)
    process(clk)
    begin
        if rising_edge(clk) then
            ready_sync <= ready_sync(1 downto 0) & byte_ready;
            strobe     <= '0';
            if ready_sync(2 downto 1) = "01" then
                if byte_idx = 0 then
                    target <= byte_in;
                else
                    strobe  <= '1';
                    start_r <= '1' when byte_idx = 1 else '0';   -- the command byte
                    data    <= byte_in;
                end if;
            end if;
        end if;
    end process;

    sys_strobe <= strobe when target = x"00" else '0';
    hid_strobe <= strobe when target = x"01" else '0';
    osd_strobe <= strobe when target = x"02" else '0';
    sdc_strobe <= strobe when target = x"03" else '0';
    cmos_strobe <= strobe when target = x"41" else '0';
    start      <= start_r;   -- only looked at with a strobe
    dout       <= data;

    reply <= sys_din when target = x"00" else
             hid_din when target = x"01" else
             sdc_din when target = x"03" else
             cmos_din when target = x"41" else
             x"00";

    -- send on the rising edge of the SPI clock
    process(spi_clk, spi_ss)
    begin
        if spi_ss = '1' then
            spi_dout <= '0';
        elsif rising_edge(spi_clk) then
            spi_dout <= reply(7 - to_integer(bit_cnt));
        end if;
    end process;

end architecture;
