-- acorn_sdc_tb.vhd: acorn_spi_slave + acorn_sdc against a model of the Pico (sdc.c's byte sequences) and of an SDHC card
-- in SPI mode. Run: bash fpga/sim/run_sdc_tb.sh (GHDL). Ends with "PASS" or fails with an assertion.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_sdc_tb is
end entity;

architecture sim of acorn_sdc_tb is
    constant CLK_HZ : integer := 48_000_000;
    signal clk      : std_logic := '0';
    signal done_sim : boolean := false;

    signal ss, sck, mosi, miso : std_logic := '1';
    signal sdc_strobe, sys_strobe, hid_strobe, osd_strobe, start : std_logic;
    signal spi_data, sdc_dout : std_logic_vector(7 downto 0);

    signal own_req, card_own : std_logic := '1';
    signal sd_cs, sd_sclk, sd_mosi, sd_miso : std_logic;

    -- the card's memory: 4 sectors (lba mod 4)
    type mem_t is array (0 to 4 * 512 - 1) of std_logic_vector(7 downto 0);
    shared variable mem : mem_t;
    signal acmd41_busy : integer := 3;     -- ACMD41 answers "busy" this many times
    signal card_inits  : integer := 0;     -- CMD0s seen

    function pattern(lba, i : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned((lba * 7 + i) mod 256, 8));
    end function;
begin
    clk <= not clk after 10.416 ns when not done_sim;

    spi : entity work.acorn_spi_slave
        port map (clk => clk, spi_ss => ss, spi_clk => sck, spi_din => mosi, spi_dout => miso,
                  sys_strobe => sys_strobe, hid_strobe => hid_strobe, osd_strobe => osd_strobe, sdc_strobe => sdc_strobe,
                  start => start, dout => spi_data, sys_din => x"00", hid_din => x"00", sdc_din => sdc_dout);

    dut : entity work.acorn_sdc
        generic map (CLK_HZ => CLK_HZ)
        port map (clk => clk, data_in_strobe => sdc_strobe, data_in_start => start, data_in => spi_data,
                  data_out => sdc_dout, own_req => own_req, card_own => card_own,
                  sd_cs => sd_cs, sd_sclk => sd_sclk, sd_mosi => sd_mosi, sd_miso => sd_miso);

    ---------------------------------------------------------------------------------------------------------------
    -- the card: SPI mode 0, takes MOSI on the rising edge, changes MISO after the falling edge
    ---------------------------------------------------------------------------------------------------------------
    card : process
        type q_t is array (0 to 1023) of std_logic_vector(7 downto 0);
        variable q          : q_t;
        variable qh, qt     : integer := 0;
        variable rx         : std_logic_vector(7 downto 0);
        variable nbit       : integer := 0;
        variable tx         : std_logic_vector(7 downto 0) := x"FF";
        variable cmd        : std_logic_vector(47 downto 0);
        variable ncmd       : integer := 0;
        variable app        : boolean := false;
        variable lba        : integer;
        variable wr_state   : integer := 0;     -- 0 none, 1 waiting for the token, 2 data
        variable wr_n       : integer;
        variable acmd_left  : integer;
        variable idle       : boolean := true;  -- in idle state (after CMD0, until ACMD41 says ready)

        procedure push(b : std_logic_vector(7 downto 0)) is
        begin
            q(qt) := b; qt := (qt + 1) mod 1024;
        end procedure;

        procedure r1(b : std_logic_vector(7 downto 0)) is
        begin
            push(x"FF"); push(b);     -- the card answers one byte later
        end procedure;
    begin
        sd_miso <= '1';
        acmd_left := acmd41_busy;
        loop
            wait until rising_edge(sd_sclk) or rising_edge(sd_cs);
            if sd_cs = '1' then
                nbit := 0;
                ncmd := 0;
                sd_miso <= '1';
            else
                rx := rx(6 downto 0) & sd_mosi;
                nbit := nbit + 1;
                if nbit = 8 then
                    nbit := 0;
                    -- a whole byte in rx
                    if wr_state = 1 then
                        if rx = x"FE" then wr_state := 2; wr_n := 0; end if;
                    elsif wr_state = 2 then
                        if wr_n < 512 then mem((lba mod 4) * 512 + wr_n) := rx; end if;
                        wr_n := wr_n + 1;
                        if wr_n = 514 then      -- data and CRC: accepted, then busy for a while
                            wr_state := 0;
                            push(x"05"); push(x"00"); push(x"00"); push(x"00"); push(x"00");
                        end if;
                    elsif ncmd = 0 and rx(7 downto 6) = "01" then
                        cmd := x"0000000000" & rx; ncmd := 1;
                    elsif ncmd > 0 then
                        cmd := cmd(39 downto 0) & rx; ncmd := ncmd + 1;
                        if ncmd = 6 then
                            ncmd := 0;
                            lba := to_integer(unsigned(cmd(39 downto 8)));
                            report "card: CMD" & integer'image(to_integer(unsigned(cmd(45 downto 40)))) &
                                   " arg " & to_hstring(cmd(39 downto 8));
                            case to_integer(unsigned(cmd(45 downto 40))) is
                                when 0  => card_inits <= card_inits + 1; idle := true; acmd_left := acmd41_busy;
                                           qh := qt; r1(x"01");
                                when 8  => r1(x"01"); push(x"00"); push(x"00"); push(x"01"); push(x"AA");
                                when 55 => app := true;
                                           if idle then r1(x"01"); else r1(x"00"); end if;
                                when 41 =>
                                    assert app report "ACMD41 without CMD55" severity failure;
                                    if acmd_left > 0 then acmd_left := acmd_left - 1; r1(x"01");
                                    else idle := false; r1(x"00"); end if;
                                when 58 => r1(x"00"); push(x"C0"); push(x"FF"); push(x"80"); push(x"00");
                                when 17 =>
                                    assert not idle report "CMD17 while idle" severity failure;
                                    r1(x"00"); push(x"FF"); push(x"FF"); push(x"FE");
                                    for i in 0 to 511 loop push(mem((lba mod 4) * 512 + i)); end loop;
                                    push(x"12"); push(x"34");
                                when 24 =>
                                    assert not idle report "CMD24 while idle" severity failure;
                                    r1(x"00"); wr_state := 1;
                                when others => r1(x"04");
                            end case;
                            if to_integer(unsigned(cmd(45 downto 40))) /= 55 then app := false; end if;
                        end if;
                    end if;
                    -- the next byte out
                    if qh /= qt then tx := q(qh); qh := (qh + 1) mod 1024; else tx := x"FF"; end if;
                else
                    tx := tx(6 downto 0) & '1';
                end if;
                wait until falling_edge(sd_sclk) or rising_edge(sd_cs);
                if sd_cs = '0' then sd_miso <= tx(7); end if;
            end if;
        end loop;
    end process;

    ---------------------------------------------------------------------------------------------------------------
    -- the Pico
    ---------------------------------------------------------------------------------------------------------------
    pico : process
        variable rx : std_logic_vector(7 downto 0);
        variable buf : mem_t;
        variable t : integer;

        procedure byte(tx : std_logic_vector(7 downto 0); r : out std_logic_vector(7 downto 0)) is
            variable v : std_logic_vector(7 downto 0);
        begin
            for i in 7 downto 0 loop
                sck <= '1'; mosi <= tx(i);   -- mode 1: set on the rising edge
                wait for 25 ns;
                sck <= '0'; v(i) := miso;    -- taken on the falling edge
                wait for 25 ns;
            end loop;
            wait for 150 ns;                 -- the gap between bytes
            r := v;
        end procedure;

        procedure begin_sdc is
            variable d : std_logic_vector(7 downto 0);
        begin
            ss <= '0'; wait for 50 ns;
            byte(x"03", d);                  -- SPI_TARGET_SDC
        end procedure;

        procedure finish is
        begin
            wait for 50 ns; ss <= '1'; wait for 300 ns;
        end procedure;

        procedure status(s : out std_logic_vector(7 downto 0)) is
            variable d : std_logic_vector(7 downto 0);
        begin
            begin_sdc; byte(x"01", d); byte(x"00", s); finish;
        end procedure;

        procedure read_sector(lba : integer; ok : out boolean) is
            variable d : std_logic_vector(7 downto 0);
            variable n : integer := 0;
        begin
            begin_sdc;
            byte(x"03", d);
            for k in 3 downto 0 loop byte(std_logic_vector(to_unsigned(lba, 32)(k * 8 + 7 downto k * 8)), d); end loop;
            loop
                byte(x"00", d);
                exit when d = x"00";
                n := n + 1;
                assert n < 100000 report "read never finishes" severity failure;
            end loop;
            for i in 0 to 511 loop byte(x"00", d); buf(i) := d; end loop;
            finish;
            ok := true;
        end procedure;

        procedure write_sector(lba : integer) is
            variable d : std_logic_vector(7 downto 0);
            variable n : integer := 0;
        begin
            begin_sdc;
            byte(x"05", d);
            for k in 3 downto 0 loop byte(std_logic_vector(to_unsigned(lba, 32)(k * 8 + 7 downto k * 8)), d); end loop;
            for i in 0 to 511 loop byte(std_logic_vector(to_unsigned((i * 3 + 1) mod 256, 8)), d); end loop;
            loop
                byte(x"00", d);
                exit when d = x"00";
                n := n + 1;
                assert n < 100000 report "write never finishes" severity failure;
            end loop;
            finish;
        end procedure;

        procedure wait_ready is
            variable s : std_logic_vector(7 downto 0);
        begin
            for i in 0 to 2000 loop
                status(s);
                if s(7 downto 4) = "1000" and s(1) = '0' then
                    report "status " & to_hstring(s);
                    return;
                end if;
                wait for 20 us;
            end loop;
            assert false report "card never ready, status " & to_hstring(s) severity failure;
        end procedure;

        variable ok : boolean;
        variable s : std_logic_vector(7 downto 0);
    begin
        for i in 0 to 4 * 512 - 1 loop mem(i) := pattern(i / 512, i mod 512); end loop;
        ss <= '1'; sck <= '0';
        own_req <= '1';
        wait for 1 us;

        -- 1: the card starts by itself while the machine is held
        assert card_own = '1' report "card not ours in the reset" severity failure;
        wait_ready;
        status(s);
        assert s(3 downto 2) = "11" report "not SDHC: " & to_hstring(s) severity failure;

        -- 2: read sector 5 (mem slot 1)
        read_sector(5, ok);
        for i in 0 to 511 loop
            assert buf(i) = pattern(1, i) report "read: byte " & integer'image(i) & " = " & to_hstring(buf(i)) &
                " not " & to_hstring(pattern(1, i)) severity failure;
        end loop;
        report "read OK";

        -- 3: write sector 6, then read it back
        write_sector(6);
        status(s);
        assert s(0) = '0' report "write error: " & to_hstring(s) severity failure;
        for i in 0 to 511 loop
            assert mem(2 * 512 + i) = std_logic_vector(to_unsigned((i * 3 + 1) mod 256, 8))
                report "card got byte " & integer'image(i) & " = " & to_hstring(mem(2 * 512 + i)) severity failure;
        end loop;
        read_sector(6, ok);
        for i in 0 to 511 loop
            assert buf(i) = std_logic_vector(to_unsigned((i * 3 + 1) mod 256, 8))
                report "read back: byte " & integer'image(i) severity failure;
        end loop;
        report "write OK";

        -- 4: the machine runs: the card is its, status says busy, a request comes back at once
        own_req <= '0';
        wait for 2 us;
        assert card_own = '0' report "card still ours with the machine running" severity failure;
        status(s);
        assert s(1) = '1' report "not busy with the machine running: " & to_hstring(s) severity failure;
        read_sector(7, ok);
        report "request while running answered";

        -- 5: held again: the card is started again and reads work
        t := card_inits;
        own_req <= '1';
        wait for 2 us;
        assert card_own = '1' report "card not ours again" severity failure;
        wait_ready;
        assert card_inits > t report "card not started again" severity failure;
        read_sector(4, ok);
        for i in 0 to 511 loop
            assert buf(i) = pattern(0, i) report "read after re-start: byte " & integer'image(i) severity failure;
        end loop;

        report "PASS";
        done_sim <= true;
        wait;
    end process;
end architecture;
