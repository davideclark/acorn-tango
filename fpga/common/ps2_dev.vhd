-- ps2_dev.vhd: the keyboard's end of a PS/2 link, for acorn-tango.
--
-- Plays the part of a PS/2 keyboard towards a core. It sends each byte it is given as an 11-bit frame (start 0, 8 data
-- bits LSB first, odd parity, stop 1) at about 12.5 kHz, changing data while the clock is high (the host samples on the
-- falling edge), with a 200 us gap between bytes. Idle lines are high.
-- The Beeb and Master cores also talk to the keyboard, and take no keys until it has answered: reset (FF -> FA AA),
-- identify (F2 -> FA AB 83) and set LEDs (ED -> FA, then the LED byte -> FA). The Atom and Electron only listen: their
-- host_clk/host_data stay at '1' and that half is optimised away.
-- All inside the FPGA and on one clock, so there are no tristates: host_* is what the core pulls low, ps2_* is the line
-- both ends see.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ps2_dev is
    generic (
        CLK_HZ : integer := 27_000_000
    );
    port (
        clk       : in  std_logic;
        byte      : in  std_logic_vector(7 downto 0);
        valid     : in  std_logic;
        take      : out std_logic;   -- one-cycle pulse: byte has been taken
        host_clk  : in  std_logic := '1';
        host_data : in  std_logic := '1';
        ps2_clk   : out std_logic;
        ps2_data  : out std_logic
    );
end entity;

architecture rtl of ps2_dev is
    constant BIT_T   : integer := CLK_HZ / 12_500;   -- 80 us per bit
    constant LOW_ON  : integer := BIT_T / 4;          -- clock low for the middle half of the bit
    constant LOW_OFF : integer := (BIT_T * 3) / 4;
    constant GAP_T   : integer := CLK_HZ / 5_000;    -- 200 us between bytes

    type state_t is (IDLE, SEND, GAP, INHIBIT, RECV);
    signal st     : state_t := IDLE;
    signal frame  : std_logic_vector(10 downto 0) := (others => '1');
    signal bitn   : integer range 0 to 10 := 0;
    signal timer  : integer range 0 to GAP_T := 0;
    signal clk_o  : std_logic := '1';
    signal data_o : std_logic := '1';

    signal is_key : std_logic := '0';                 -- the frame being sent is a key, not a reply
    signal again  : std_logic := '0';                 -- a key frame was cut short by the host: send it again
    signal cmd    : std_logic_vector(7 downto 0) := (others => '0');
    signal reply  : std_logic_vector(23 downto 0) := (others => '0');   -- next reply in the low byte
    signal nreply : integer range 0 to 3 := 0;

    function make_frame(b : std_logic_vector(7 downto 0)) return std_logic_vector is
        variable p : std_logic := '1';
    begin
        for i in b'range loop
            p := p xor b(i);
        end loop;
        return '1' & p & b & '0';
    end function;
begin

    ps2_clk  <= clk_o and host_clk;
    ps2_data <= data_o and host_data;

    process(clk)
    begin
        if rising_edge(clk) then
            take <= '0';
            case st is
                when IDLE =>
                    clk_o  <= '1';
                    data_o <= '1';
                    bitn   <= 0;
                    timer  <= 0;
                    if host_clk = '0' then
                        st <= INHIBIT;
                    elsif nreply /= 0 then
                        frame  <= make_frame(reply(7 downto 0));
                        reply  <= x"00" & reply(23 downto 8);
                        nreply <= nreply - 1;
                        is_key <= '0';
                        st     <= SEND;
                    elsif again = '1' then
                        again  <= '0';                -- frame still holds it
                        is_key <= '1';
                        st     <= SEND;
                    elsif valid = '1' then
                        frame  <= make_frame(byte);
                        take   <= '1';
                        is_key <= '1';
                        st     <= SEND;
                    end if;

                when SEND =>
                    if host_clk = '0' then            -- the host wants to talk: stop at once
                        clk_o  <= '1';
                        data_o <= '1';
                        again  <= is_key;
                        st     <= INHIBIT;
                    else
                        data_o <= frame(bitn);
                        if timer = LOW_ON then
                            clk_o <= '0';
                        elsif timer = LOW_OFF then
                            clk_o <= '1';
                        end if;
                        if timer = BIT_T - 1 then
                            timer <= 0;
                            if bitn = 10 then
                                st <= GAP;
                            else
                                bitn <= bitn + 1;
                            end if;
                        else
                            timer <= timer + 1;
                        end if;
                    end if;

                when GAP =>
                    clk_o  <= '1';
                    data_o <= '1';
                    if host_clk = '0' then
                        st <= INHIBIT;
                    elsif timer = GAP_T - 1 then
                        timer <= 0;
                        st    <= IDLE;
                    else
                        timer <= timer + 1;
                    end if;

                when INHIBIT =>
                    -- the host holds the clock low; if it lets go with data low, it has a byte for us
                    bitn  <= 0;
                    timer <= 0;
                    if host_clk = '1' then
                        if host_data = '0' then
                            st <= RECV;
                        else
                            st <= IDLE;
                        end if;
                    end if;

                when RECV =>
                    -- we clock 11 bits: 8 data, parity, stop, then our acknowledge (data low). The host changes data
                    -- after the falling edge, so it is sampled at the end of the low half.
                    if bitn = 10 then
                        data_o <= '0';
                    end if;
                    if timer = LOW_ON then
                        clk_o <= '0';
                    elsif timer = LOW_OFF then
                        clk_o <= '1';
                        if bitn < 8 then
                            cmd <= host_data & cmd(7 downto 1);
                        end if;
                    end if;
                    if timer = BIT_T - 1 then
                        timer <= 0;
                        if bitn = 10 then
                            data_o <= '1';
                            case cmd is
                                when x"FF" =>                        -- reset: ack, self-test passed
                                    reply  <= x"00AAFA";
                                    nreply <= 2;
                                when x"F2" =>                        -- identify: ack, a keyboard
                                    reply  <= x"83ABFA";
                                    nreply <= 3;
                                when others =>                       -- set LEDs, its data byte, anything else: ack
                                    reply  <= x"0000FA";
                                    nreply <= 1;
                            end case;
                            st <= GAP;
                        else
                            bitn <= bitn + 1;
                        end if;
                    else
                        timer <= timer + 1;
                    end if;
            end case;
        end if;
    end process;

end architecture;
