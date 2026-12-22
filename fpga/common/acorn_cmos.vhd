-- acorn_cmos.vhd: the Master's CMOS RAM for the Pico, for acorn-tango (the shield has no battery-backed RTC/CMOS chip:
-- the Dock's I2C pins are the Pico link here).
--
-- The core's rtc.vhd has a second port into its 64-byte RTC/CMOS RAM (rtc_mgmt_*), 9 bits a byte: bit 8 is set when
-- the 6502 wrote it. This block reads the RAM round and round through that port and keeps a copy. A byte the 6502 has
-- written (bit 8) that differs from the copy is marked as changed. The Pico (rp2040/acorn.c) asks for the changes now
-- and then and keeps the CMOS bytes in its flash; at its start, with the machine held in reset, it writes them back
-- here (bit 8 clear, so they don't count as changes).
--
-- SPI target 0x41 ('A', acorn-tango's own: FPGA-Companion's targets are 0-4):
--   CMD 0  id: 'C', 64
--   CMD 1  read: 8 bytes of the changed mask (bit n = RAM byte n, byte 0 first, LSB first), then the 64 bytes of the copy.
--          The mask is taken and cleared at the command.
--   CMD 2  write: address, value, address, value, ...

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_cmos is
    port (
        clk            : in  std_logic;
        data_in_strobe : in  std_logic;
        data_in_start  : in  std_logic;
        data_in        : in  std_logic_vector(7 downto 0);
        data_out       : out std_logic_vector(7 downto 0);

        mgmt_we        : out std_logic;
        mgmt_addr      : out std_logic_vector(5 downto 0);
        mgmt_din       : out std_logic_vector(8 downto 0);
        mgmt_dout      : in  std_logic_vector(8 downto 0)
    );
end entity;

architecture rtl of acorn_cmos is
    type copy_t is array (0 to 63) of std_logic_vector(7 downto 0);
    signal copy    : copy_t := (others => (others => '0'));
    signal changed : std_logic_vector(63 downto 0) := (others => '0');
    signal snap    : std_logic_vector(63 downto 0) := (others => '0');

    signal scan    : unsigned(5 downto 0) := (others => '0');
    signal phase   : integer range 0 to 2 := 0;
    signal we      : std_logic := '0';
    signal addr    : std_logic_vector(5 downto 0) := (others => '0');
    signal din     : std_logic_vector(8 downto 0) := (others => '0');

    signal command : std_logic_vector(7 downto 0) := (others => '0');
    signal idx     : integer range 0 to 127 := 0;
    signal dout    : std_logic_vector(7 downto 0) := (others => '0');
    signal w_addr  : std_logic_vector(5 downto 0) := (others => '0');
    signal w_data  : std_logic_vector(7 downto 0) := (others => '0');
    signal w_pend  : std_logic := '0';
    signal clear   : std_logic := '0';

    function reply(i : integer; s : std_logic_vector(63 downto 0); c : copy_t) return std_logic_vector is
    begin
        if i < 8 then
            return s(8 * i + 7 downto 8 * i);
        elsif i < 72 then
            return c(i - 8);
        else
            return x"00";
        end if;
    end function;
begin

    data_out  <= dout;
    mgmt_we   <= we;
    mgmt_addr <= addr;
    mgmt_din  <= din;

    process(clk)
        variable ch : std_logic_vector(63 downto 0);
    begin
        if rising_edge(clk) then
            we <= '0';
            ch := changed;
            if clear = '1' then
                ch := (others => '0');
            end if;

            -- the RAM: a write from the Pico first, else the next byte of the scan
            case phase is
                when 0 =>
                    if w_pend = '1' then
                        we     <= '1';
                        addr   <= w_addr;
                        din    <= '0' & w_data;
                        copy(to_integer(unsigned(w_addr))) <= w_data;
                        w_pend <= '0';
                    else
                        addr  <= std_logic_vector(scan);
                        phase <= 1;
                    end if;
                when 1 =>
                    phase <= 2;                          -- the RAM's output is registered
                when 2 =>
                    if mgmt_dout(8) = '1' and mgmt_dout(7 downto 0) /= copy(to_integer(scan)) then
                        ch(to_integer(scan)) := '1';
                    end if;
                    copy(to_integer(scan)) <= mgmt_dout(7 downto 0);
                    scan  <= scan + 1;
                    phase <= 0;
            end case;

            -- SPI
            clear <= '0';
            if data_in_strobe = '1' then
                if data_in_start = '1' then
                    command <= data_in;
                    idx     <= 0;
                    case data_in is
                        when x"00" => dout <= x"43";                -- 'C'
                        when x"01" =>
                            snap  <= ch;
                            clear <= '1';
                            dout  <= ch(7 downto 0);
                        when others => dout <= x"00";
                    end case;
                else
                    if idx /= 127 then
                        idx <= idx + 1;
                    end if;
                    case command is
                        when x"00" =>
                            dout <= std_logic_vector(to_unsigned(64, 8));
                        when x"01" =>
                            dout <= reply(idx + 1, snap, copy);
                        when x"02" =>
                            if idx mod 2 = 0 then
                                w_addr <= data_in(5 downto 0);
                            else
                                w_data <= data_in;
                                w_pend <= '1';
                            end if;
                        when others =>
                            null;
                    end case;
                end if;
            end if;
            changed <= ch;
        end if;
    end process;

end architecture;
