-- acorn_sdc.vhd: the Pico's access to the SD card (FPGA-Companion SPI target 3, "SDC"), for acorn-tango.
--
-- The Acorn cores drive the card themselves in SPI mode (MMFS, AtoMMC). The Pico gets it only while the machine is held
-- in reset (own_req = the bridge's machine_reset), and keeps it until a transfer that has begun is finished; the core's
-- card lines are switched over in the bridge (card_own). The cores leave the card alone in their reset (the Beeb's and
-- Electron's SPI_Port: chip select high, clock low) and start it again afterwards, so nothing has to be handed back.
--
-- The protocol is FPGA-Companion's (sdc.c), so the same Pico firmware talks to NanoMig and to these cores:
--   CMD 1 STATUS     reply: status, then 0 (no requests from the core) for every further byte
--                    status: 7..4 card state (0001 starting, 1000 ready, 1111 failed or no card),
--                            3..2 type (01 SDv1, 10 SDv2, 11 SDHC), 1 busy (also: machine running), 0 last write failed
--   CMD 3 MCU_READ   4 bytes sector (MSB first); then every byte answers non-zero while busy, 0 when the sector is
--                    there, then the 512 bytes follow
--   CMD 5 MCU_WRITE  4 bytes sector, 512 bytes data; then every byte answers non-zero while busy, 0 when done
-- Others are ignored. A card that fails a transfer is started again at the next one.
-- Replies are one byte behind, as in all targets of acorn_spi_slave: data_out after a strobe goes out with the next byte.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_sdc is
    generic (
        CLK_HZ : integer := 27_000_000
    );
    port (
        clk            : in  std_logic;

        -- from acorn_spi_slave (target 3)
        data_in_strobe : in  std_logic;
        data_in_start  : in  std_logic;
        data_in        : in  std_logic_vector(7 downto 0);
        data_out       : out std_logic_vector(7 downto 0);

        own_req        : in  std_logic;   -- the machine is held in reset: the card may be taken
        card_own       : out std_logic;   -- the card's lines are ours

        sd_cs          : out std_logic;
        sd_sclk        : out std_logic;
        sd_mosi        : out std_logic;
        sd_miso        : in  std_logic
    );
end entity;

architecture rtl of acorn_sdc is
    constant SLOW_HALF : integer := CLK_HZ / 800_000;              -- 400 kHz while the card starts
    constant FAST_HALF : integer := (CLK_HZ + 15_999_999) / 16_000_000;   -- at most 8 MHz, as the cores' SPI_Port

    -- the sector buffer, shared by the Pico side and the card side (never at the same time)
    type ram_t is array (0 to 511) of std_logic_vector(7 downto 0);
    signal ram       : ram_t;
    signal ram_addr  : unsigned(8 downto 0);
    signal ram_din   : std_logic_vector(7 downto 0);
    signal ram_we    : std_logic;
    signal ram_q     : std_logic_vector(7 downto 0);

    -- byte engine (SPI mode 0)
    signal x_start   : std_logic := '0';
    signal x_tx      : std_logic_vector(7 downto 0) := x"FF";
    signal x_rx      : std_logic_vector(7 downto 0) := x"FF";
    signal x_busy    : std_logic := '0';
    signal x_fast    : std_logic := '0';
    signal x_sh      : std_logic_vector(7 downto 0) := x"FF";
    signal x_bit     : integer range 0 to 7 := 0;
    signal x_div     : integer range 0 to SLOW_HALF := 0;
    signal x_high    : std_logic := '0';
    signal sclk_r    : std_logic := '0';
    signal mosi_r    : std_logic := '1';

    -- card side
    type state_t is (C_OFF, C_INIT_CLK, C_INIT_CMD0, C_INIT_CMD0_R, C_INIT_CMD8, C_INIT_CMD8_R, C_INIT_R7,
                     C_INIT_CMD55, C_INIT_ACMD41, C_INIT_ACMD41_R, C_INIT_CMD58_R, C_INIT_OCR, C_INIT_CMD16_R,
                     C_END, C_READY, C_FAIL,
                     C_RD_R, C_RD_TOKEN, C_RD_DATA, C_RD_CRC,
                     C_WR_R, C_WR_TOKEN, C_WR_DATA, C_WR_CRC, C_WR_RESP, C_WR_BUSY,
                     C_CMD, C_CMD_BYTES, C_CMD_RESP, C_BYTE_WAIT);
    signal st, ret, cmd_ret : state_t := C_OFF;
    signal cmd_buf   : std_logic_vector(47 downto 0);
    signal cmd_n     : integer range 0 to 7 := 0;
    signal r1        : std_logic_vector(7 downto 0) := x"FF";
    signal tries     : integer range 0 to 8191 := 0;
    signal cnt       : integer range 0 to 1023 := 0;
    signal wait_cnt  : unsigned(23 downto 0) := (others => '0');
    signal cs_r      : std_logic := '1';
    signal v2, sdhc  : std_logic := '0';
    signal card_state: std_logic_vector(3 downto 0) := "0000";
    signal card_type : std_logic_vector(1 downto 0) := "00";
    signal own       : std_logic := '0';
    signal own_req_d : std_logic := '0';
    signal need_init : std_logic := '1';
    signal wr_err    : std_logic := '0';
    signal c_addr    : unsigned(8 downto 0) := (others => '0');
    signal c_we      : std_logic := '0';
    signal c_din     : std_logic_vector(7 downto 0) := x"00";
    signal c_active  : std_logic;
    signal req_rd, req_wr : std_logic := '0';
    signal done      : std_logic := '0';     -- the last request is finished (pulse)

    -- Pico side
    type pstate_t is (P_IDLE, P_STATUS, P_LBA, P_RD_WAIT, P_RD_FIRST, P_RD_DATA, P_WR_DATA, P_WR_WAIT);
    signal ps        : pstate_t := P_IDLE;
    signal p_cmd     : std_logic_vector(7 downto 0) := x"00";
    signal lba       : std_logic_vector(31 downto 0) := (others => '0');
    signal lba_n     : integer range 0 to 3 := 0;
    signal p_addr    : unsigned(8 downto 0) := (others => '0');
    signal p_we      : std_logic := '0';
    signal p_din     : std_logic_vector(7 downto 0) := x"00";
    signal p_pending : std_logic := '0';    -- a request of the Pico runs
    signal p_done    : std_logic := '0';    -- and is finished
    signal dout      : std_logic_vector(7 downto 0) := x"00";
    signal busy      : std_logic;
begin

    -- buffer: one port, switched between the two sides. The card side has it from a request until it is done (the Pico
    -- side waits meanwhile); the Pico's last byte of a write is stored in the clock the request starts, so it comes first
    c_active <= (req_rd or req_wr) and not p_we;
    ram_addr <= c_addr when c_active = '1' else p_addr;
    ram_we   <= c_we   when c_active = '1' else p_we;
    ram_din  <= c_din  when c_active = '1' else p_din;

    process(clk)
    begin
        if rising_edge(clk) then
            if ram_we = '1' then ram(to_integer(ram_addr)) <= ram_din; end if;
            ram_q <= ram(to_integer(ram_addr));
        end if;
    end process;

    -- byte engine: clock low between bytes, MOSI set before the rising edge, MISO taken on it
    process(clk)
    begin
        if rising_edge(clk) then
            if x_busy = '0' then
                if x_start = '1' then
                    x_busy <= '1';
                    x_sh   <= x_tx;
                    mosi_r <= x_tx(7);
                    x_bit  <= 7;
                    x_high <= '0';
                    x_div  <= 0;
                end if;
            elsif (x_fast = '1' and x_div = FAST_HALF - 1) or (x_fast = '0' and x_div = SLOW_HALF - 1) then
                x_div <= 0;
                if x_high = '0' then
                    sclk_r <= '1';
                    x_high <= '1';
                    x_sh   <= x_sh(6 downto 0) & sd_miso;
                else
                    sclk_r <= '0';
                    x_high <= '0';
                    if x_bit = 0 then
                        x_busy <= '0';
                        x_rx   <= x_sh;
                        mosi_r <= '1';
                    else
                        x_bit  <= x_bit - 1;
                        mosi_r <= x_sh(7);
                    end if;
                end if;
            else
                x_div <= x_div + 1;
            end if;
        end if;
    end process;

    sd_cs    <= cs_r;
    sd_sclk  <= sclk_r;
    sd_mosi  <= mosi_r;
    card_own <= own;

    -- card side
    process(clk)
        -- a byte goes out (and one comes in, in x_rx), then st goes to next
        procedure xfer(b : std_logic_vector(7 downto 0); next_st : state_t) is
        begin
            x_tx    <= b;
            x_start <= '1';
            ret     <= next_st;
            st      <= C_BYTE_WAIT;
        end procedure;
        -- a command: one 0xFF, the six bytes, then R1 (up to 10 bytes) in r1; then st goes to next
        procedure command(idx : integer; arg : std_logic_vector(31 downto 0); crc : std_logic_vector(7 downto 0);
                          next_st : state_t) is
        begin
            cmd_buf <= "01" & std_logic_vector(to_unsigned(idx, 6)) & arg & crc;
            cmd_ret <= next_st;
            cs_r    <= '0';
            xfer(x"FF", C_CMD_BYTES);
            cmd_n   <= 0;
        end procedure;
    begin
        if rising_edge(clk) then
            x_start <= '0';
            done    <= '0';
            c_we    <= '0';
            own_req_d <= own_req;

            -- the card is ours from the reset on, and stays ours while anything runs
            if own_req = '1' then
                own <= '1';
            elsif st = C_READY or st = C_FAIL or st = C_OFF then
                own <= '0';
            end if;

            case st is
                when C_OFF | C_READY | C_FAIL =>
                    cs_r <= '1';
                    -- the machine may have used the card meanwhile: start it again whenever it comes back to us
                    if own_req = '1' and own_req_d = '0' then need_init <= '1'; end if;
                    if own = '1' and need_init = '1' then
                        need_init  <= '0';
                        card_state <= "0001";
                        x_fast     <= '0';
                        cnt        <= 0;
                        tries      <= 0;
                        st         <= C_INIT_CLK;
                    elsif own = '1' and st = C_READY and req_rd = '1' then
                        if sdhc = '1' then command(17, lba, x"01", C_RD_R);
                        else command(17, lba(22 downto 0) & "000000000", x"01", C_RD_R); end if;
                    elsif own = '1' and st = C_READY and req_wr = '1' then
                        if sdhc = '1' then command(24, lba, x"01", C_WR_R);
                        else command(24, lba(22 downto 0) & "000000000", x"01", C_WR_R); end if;
                    elsif (req_rd = '1' or req_wr = '1') and done = '0' then
                        -- no card, or the machine has it: answer at once (the data is rubbish, the status says why)
                        done <= '1';
                        if req_wr = '1' then wr_err <= '1'; end if;
                    end if;

                -- start: 80 clocks with chip select high
                when C_INIT_CLK =>
                    cs_r <= '1';
                    if cnt = 10 then
                        cnt <= 0;
                        st  <= C_INIT_CMD0;
                    else
                        cnt <= cnt + 1;
                        xfer(x"FF", C_INIT_CLK);
                    end if;
                when C_INIT_CMD0 =>
                    command(0, x"00000000", x"95", C_INIT_CMD0_R);
                when C_INIT_CMD0_R =>
                    if r1 = x"01" then
                        st <= C_INIT_CMD8;
                    elsif tries = 20 then
                        st <= C_END; card_state <= "1111";
                    else
                        tries <= tries + 1; cs_r <= '1'; st <= C_INIT_CMD0;
                    end if;
                when C_INIT_CMD8 =>
                    command(8, x"000001AA", x"87", C_INIT_CMD8_R);
                when C_INIT_CMD8_R =>
                    tries <= 0;
                    cnt   <= 0;
                    if r1(2) = '1' then        -- illegal command: an SDv1 card
                        v2 <= '0'; st <= C_INIT_CMD55;
                    else
                        v2 <= '1'; xfer(x"FF", C_INIT_R7);
                    end if;
                when C_INIT_R7 =>               -- four bytes of R7, the last one echoes AA
                    if cnt = 3 then
                        cnt <= 0;
                        if x_rx = x"AA" then st <= C_INIT_CMD55; else st <= C_END; card_state <= "1111"; end if;
                    else
                        cnt <= cnt + 1; xfer(x"FF", C_INIT_R7);
                    end if;
                when C_INIT_CMD55 =>
                    command(55, x"00000000", x"01", C_INIT_ACMD41);
                when C_INIT_ACMD41 =>
                    if v2 = '1' then command(41, x"40000000", x"01", C_INIT_ACMD41_R);
                    else command(41, x"00000000", x"01", C_INIT_ACMD41_R); end if;
                when C_INIT_ACMD41_R =>
                    if r1 = x"00" then
                        if v2 = '1' then command(58, x"00000000", x"01", C_INIT_CMD58_R);
                        else command(16, x"00000200", x"01", C_INIT_CMD16_R); end if;
                    elsif tries = 8000 then    -- about 3 s
                        st <= C_END; card_state <= "1111";
                    else
                        tries <= tries + 1; st <= C_INIT_CMD55;
                    end if;
                when C_INIT_CMD58_R =>
                    cnt <= 0;
                    xfer(x"FF", C_INIT_OCR);
                when C_INIT_OCR =>              -- OCR: bit 30 (CCS) = block addresses
                    if cnt = 0 then sdhc <= x_rx(6); end if;
                    if cnt = 3 then
                        card_type <= "11" when sdhc = '1' else "10";
                        card_state <= "1000";
                        st <= C_END;
                    else
                        cnt <= cnt + 1; xfer(x"FF", C_INIT_OCR);
                    end if;
                when C_INIT_CMD16_R =>
                    sdhc <= '0';
                    if r1 = x"00" then card_type <= "01"; card_state <= "1000"; else card_state <= "1111"; end if;
                    st <= C_END;

                -- after a command or transfer: chip select high, one more byte of clocks
                when C_END =>
                    cs_r <= '1';
                    xfer(x"FF", C_READY);
                    if card_state /= "1000" then ret <= C_FAIL; end if;
                    if card_state = "1000" then x_fast <= '1'; end if;

                -- read a sector
                when C_RD_R =>
                    wait_cnt <= (others => '0');
                    if r1 = x"00" then xfer(x"FF", C_RD_TOKEN);
                    else need_init <= '1'; done <= '1'; st <= C_END; end if;
                when C_RD_TOKEN =>
                    if x_rx = x"FE" then
                        c_addr <= (others => '1');      -- the first byte goes to 0
                        cnt    <= 0;
                        xfer(x"FF", C_RD_DATA);
                    elsif x_rx /= x"FF" or wait_cnt = 200_000 then
                        need_init <= '1'; done <= '1'; st <= C_END;
                    else
                        wait_cnt <= wait_cnt + 1; xfer(x"FF", C_RD_TOKEN);
                    end if;
                when C_RD_DATA =>
                    c_addr <= c_addr + 1;
                    c_din  <= x_rx;
                    c_we   <= '1';
                    if c_addr = 510 then
                        cnt <= 0; xfer(x"FF", C_RD_CRC);
                    else
                        xfer(x"FF", C_RD_DATA);
                    end if;
                when C_RD_CRC =>
                    if cnt = 1 then
                        done <= '1'; st <= C_END;
                    else
                        cnt <= cnt + 1; xfer(x"FF", C_RD_CRC);
                    end if;

                -- write a sector
                when C_WR_R =>
                    if r1 = x"00" then
                        c_addr <= (others => '0');      -- ram_q has byte 0 when the token is out
                        xfer(x"FF", C_WR_TOKEN);
                    else
                        wr_err <= '1'; need_init <= '1'; done <= '1'; st <= C_END;
                    end if;
                when C_WR_TOKEN =>
                    xfer(x"FE", C_WR_DATA);
                when C_WR_DATA =>
                    xfer(ram_q, C_WR_DATA);
                    c_addr <= c_addr + 1;
                    if c_addr = 511 then cnt <= 0; ret <= C_WR_CRC; end if;
                when C_WR_CRC =>                     -- two CRC bytes, then the byte that brings the data response
                    if cnt = 3 then
                        st <= C_WR_RESP;
                    else
                        cnt <= cnt + 1; xfer(x"FF", C_WR_CRC);
                    end if;
                when C_WR_RESP =>                    -- data response xxx0sss1: 00101 = accepted
                    xfer(x"FF", C_WR_BUSY);
                    wait_cnt <= (others => '0');
                    if x_rx(4 downto 0) /= "00101" then wr_err <= '1'; need_init <= '1'; end if;
                when C_WR_BUSY =>                    -- the card holds MISO low while it writes
                    if x_rx = x"FF" then
                        done <= '1'; st <= C_END;
                    elsif wait_cnt = 4_000_000 then
                        wr_err <= '1'; need_init <= '1'; done <= '1'; st <= C_END;
                    else
                        wait_cnt <= wait_cnt + 1; xfer(x"FF", C_WR_BUSY);
                    end if;

                -- command subroutine
                when C_CMD_BYTES =>
                    if cmd_n = 6 then
                        cnt <= 0;
                        xfer(x"FF", C_CMD_RESP);
                    else
                        cmd_n   <= cmd_n + 1;
                        cmd_buf <= cmd_buf(39 downto 0) & x"00";
                        xfer(cmd_buf(47 downto 40), C_CMD_BYTES);
                    end if;
                when C_CMD_RESP =>
                    if x_rx(7) = '0' or cnt = 9 then
                        r1 <= x_rx;
                        st <= cmd_ret;
                    else
                        cnt <= cnt + 1; xfer(x"FF", C_CMD_RESP);
                    end if;

                when C_BYTE_WAIT =>
                    if x_start = '0' and x_busy = '0' then st <= ret; end if;

                when others => st <= C_FAIL;
            end case;

            if st = C_WR_R and r1 = x"00" then wr_err <= '0'; end if;   -- a new write clears the old error
        end if;
    end process;

    busy <= '1' when own_req = '0' or not (st = C_READY or st = C_FAIL or st = C_OFF) or p_pending = '1' else '0';

    -- Pico side
    process(clk)
    begin
        if rising_edge(clk) then
            p_we <= '0';
            if done = '1' then
                p_done <= '1';
                req_rd <= '0';
                req_wr <= '0';
            end if;

            if data_in_strobe = '1' then
                if data_in_start = '1' then
                    p_cmd <= data_in;
                    lba_n <= 0;
                    dout  <= x"00";
                    ps    <= P_IDLE;
                    if data_in = x"01" then
                        dout <= card_state & card_type & busy & wr_err;
                        ps   <= P_STATUS;
                    elsif data_in = x"03" or data_in = x"05" then
                        ps <= P_LBA;
                    end if;
                else
                    case ps is
                        when P_STATUS =>
                            dout <= x"00";
                        when P_LBA =>
                            lba <= lba(23 downto 0) & data_in;
                            if lba_n = 3 then
                                if p_cmd = x"03" then
                                    req_rd    <= '1';
                                    p_pending <= '1';
                                    p_done    <= '0';
                                    dout      <= x"01";
                                    ps        <= P_RD_WAIT;
                                else
                                    p_addr <= (others => '0');
                                    ps     <= P_WR_DATA;
                                end if;
                            else
                                lba_n <= lba_n + 1;
                            end if;
                        when P_RD_WAIT =>
                            if p_done = '1' then
                                dout   <= x"00";
                                p_addr <= (others => '0');
                                ps     <= P_RD_FIRST;
                            else
                                dout <= x"01";
                            end if;
                        when P_RD_FIRST | P_RD_DATA =>   -- ram_q holds the byte at p_addr
                            dout   <= ram_q;
                            p_addr <= p_addr + 1;
                            ps     <= P_RD_DATA;
                            if p_addr = 511 then p_pending <= '0'; ps <= P_IDLE; end if;
                        when P_WR_DATA =>
                            p_din <= data_in;
                            p_we  <= '1';
                            dout  <= x"01";
                            if p_addr = 511 then
                                req_wr    <= '1';
                                p_pending <= '1';
                                p_done    <= '0';
                                ps        <= P_WR_WAIT;
                            end if;
                        when P_WR_WAIT =>
                            if p_done = '1' then
                                dout <= x"00"; p_pending <= '0'; ps <= P_IDLE;
                            else
                                dout <= x"01";
                            end if;
                        when others =>
                            dout <= x"00";
                    end case;
                end if;
            end if;

            -- after a write strobe: the next buffer place (p_we is one clock: the address moves after it)
            if p_we = '1' then p_addr <= p_addr + 1; end if;
        end if;
    end process;

    data_out <= dout;

end architecture;
