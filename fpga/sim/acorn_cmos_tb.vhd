-- acorn_cmos_tb.vhd: acorn_cmos.vhd against a model of rtc.vhd's RAM (port A = the 6502, port B = ours), with the
-- Pico's SPI bytes as strobes. Checks: the Pico's writes land (and are not changes), a 6502 write is reported once,
-- the copy reads back.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_cmos_tb is
end entity;

architecture sim of acorn_cmos_tb is
    signal clk : std_logic := '0';
    signal done : boolean := false;
    signal stb, start : std_logic := '0';
    signal din, dout : std_logic_vector(7 downto 0) := x"00";
    signal we : std_logic;
    signal addr : std_logic_vector(5 downto 0);
    signal wd, rd : std_logic_vector(8 downto 0);
    type ram_t is array (0 to 63) of std_logic_vector(8 downto 0);
    shared variable ram : ram_t := (others => '0' & x"11");
    signal cpu_we : std_logic := '0';
    signal cpu_addr : integer range 0 to 63 := 0;
    signal cpu_data : std_logic_vector(7 downto 0) := x"00";
begin
    clk <= not clk after 10.4 ns when not done;

    dut : entity work.acorn_cmos
        port map (clk => clk, data_in_strobe => stb, data_in_start => start, data_in => din, data_out => dout,
                  mgmt_we => we, mgmt_addr => addr, mgmt_din => wd, mgmt_dout => rd);

    process(clk)
    begin
        if rising_edge(clk) then
            if cpu_we = '1' then ram(cpu_addr) := '1' & cpu_data; end if;     -- the 6502: dirty bit set
            if we = '1' then ram(to_integer(unsigned(addr))) := wd; end if;
            rd <= ram(to_integer(unsigned(addr)));
        end if;
    end process;

    process
        -- one SPI byte: returns what the FPGA had ready for it (the reply to the byte before)
        procedure xfer(b : std_logic_vector(7 downto 0); first : std_logic; r : out std_logic_vector(7 downto 0)) is
        begin
            r := dout;
            din <= b; start <= first; stb <= '1';
            wait until rising_edge(clk);
            stb <= '0'; start <= '0';
            for i in 1 to 40 loop wait until rising_edge(clk); end loop;      -- about 1 us between bytes
        end procedure;
        variable r : std_logic_vector(7 downto 0);
        type bytes_t is array (0 to 71) of std_logic_vector(7 downto 0);
        variable got : bytes_t;
        procedure read_all is
        begin
            xfer(x"01", '1', r);
            for i in 0 to 71 loop xfer(x"00", '0', got(i)); end loop;
        end procedure;
    begin
        for i in 1 to 300 loop wait until rising_edge(clk); end loop;
        -- id
        xfer(x"00", '1', r); xfer(x"00", '0', r);
        assert r = x"43" report "id: " & to_hstring(r) severity error;
        -- the Pico puts back CMOS 0 and 49 (RAM 14 and 63)
        xfer(x"02", '1', r); xfer(x"0E", '0', r); xfer(x"A5", '0', r); xfer(x"3F", '0', r); xfer(x"5A", '0', r);
        for i in 1 to 500 loop wait until rising_edge(clk); end loop;
        assert ram(14) = '0' & x"A5" and ram(63) = '0' & x"5A" report "Pico's writes not in the RAM" severity error;
        read_all;
        assert got(0 to 7) = (0 to 7 => x"00") report "a change reported after the Pico's writes" severity error;
        assert got(8 + 14) = x"A5" and got(8 + 63) = x"5A" and got(8 + 1) = x"11" report "copy wrong" severity error;
        -- the 6502 writes RAM 30 (CMOS 16)
        wait until rising_edge(clk);
        cpu_addr <= 30; cpu_data <= x"B6"; cpu_we <= '1';
        wait until rising_edge(clk);
        cpu_we <= '0';
        for i in 1 to 500 loop wait until rising_edge(clk); end loop;
        read_all;
        assert got(3) = x"40" and got(0) = x"00" and got(1) = x"00" and got(2) = x"00" and got(4) = x"00"
            report "mask: " & to_hstring(got(3)) severity error;
        assert got(8 + 30) = x"B6" report "copy of 30: " & to_hstring(got(8 + 30)) severity error;
        -- asked again: nothing new
        for i in 1 to 500 loop wait until rising_edge(clk); end loop;
        read_all;
        assert got(3) = x"00" report "change reported twice" severity error;
        report "PASS";
        done <= true;
        wait;
    end process;
end architecture;
