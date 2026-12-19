-- ps2_dev_tx.vhd: the device end of a PS/2 link (device to host only), for acorn-tango.
--
-- Plays the part of a PS/2 keyboard towards a core's PS/2 receiver: sends each byte it is given as an 11-bit frame
-- (start 0, 8 data bits LSB first, odd parity, stop 1) at about 12.5 kHz, changing data while the clock is high
-- (the host samples on the falling edge), with a 200 us gap between bytes. Idle lines are high.
-- Host-to-device commands (keyboard LEDs, resets) are not supported: the Atom and Electron cores only listen.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ps2_dev_tx is
    generic (
        CLK_HZ : integer := 27_000_000
    );
    port (
        clk      : in  std_logic;
        byte     : in  std_logic_vector(7 downto 0);
        valid    : in  std_logic;
        take     : out std_logic;   -- one-cycle pulse: byte has been taken
        ps2_clk  : out std_logic;
        ps2_data : out std_logic
    );
end entity;

architecture rtl of ps2_dev_tx is
    constant BIT_T   : integer := CLK_HZ / 12_500;   -- 80 us per bit
    constant LOW_ON  : integer := BIT_T / 4;          -- clock low for the middle half of the bit
    constant LOW_OFF : integer := (BIT_T * 3) / 4;
    constant GAP_T   : integer := CLK_HZ / 5_000;    -- 200 us between bytes

    type state_t is (IDLE, SEND, GAP);
    signal st     : state_t := IDLE;
    signal frame  : std_logic_vector(10 downto 0) := (others => '1');
    signal bitn   : integer range 0 to 10 := 0;
    signal timer  : integer range 0 to GAP_T := 0;
    signal clk_o  : std_logic := '1';
    signal data_o : std_logic := '1';

    function odd_parity(b : std_logic_vector(7 downto 0)) return std_logic is
        variable p : std_logic := '1';
    begin
        for i in b'range loop
            p := p xor b(i);
        end loop;
        return p;
    end function;
begin

    ps2_clk  <= clk_o;
    ps2_data <= data_o;

    process(clk)
    begin
        if rising_edge(clk) then
            take <= '0';
            case st is
                when IDLE =>
                    clk_o  <= '1';
                    data_o <= '1';
                    if valid = '1' then
                        frame <= '1' & odd_parity(byte) & byte & '0';
                        take  <= '1';
                        bitn  <= 0;
                        timer <= 0;
                        st    <= SEND;
                    end if;

                when SEND =>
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

                when GAP =>
                    clk_o  <= '1';
                    data_o <= '1';
                    if timer = GAP_T - 1 then
                        timer <= 0;
                        st    <= IDLE;
                    else
                        timer <= timer + 1;
                    end if;
            end case;
        end if;
    end process;

end architecture;
