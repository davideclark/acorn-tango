-- acorn_dbg_uart.vhd: diagnostic builds only (fpga/patch_top.py --debug-leds). About 20 times a second it sends a
-- line "AT b=XX s=XX c=XX x=(22 hex digits)\r\n" (hex) at 115200 8N1 on the Tang's UART, which the BL616 passes to the PC's USB serial
-- port: b = bridge state, s = SPI bytes received (wraps), c = core state. Bit meanings are in patch_top.py.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_dbg_uart is
    generic (
        CLK_HZ : integer := 27_000_000;
        BAUD   : integer := 115_200
    );
    port (
        clk    : in  std_logic;
        b      : in  std_logic_vector(7 downto 0);
        s      : in  std_logic_vector(7 downto 0);
        c      : in  std_logic_vector(7 downto 0);
        x      : in  std_logic_vector(87 downto 0) := (others => '0');   -- the Electron's processor
        tx     : out std_logic
    );
end entity;

architecture rtl of acorn_dbg_uart is
    constant BIT_T  : integer := CLK_HZ / BAUD;
    constant PERIOD_T : integer := CLK_HZ / 20;
    constant LEN    : integer := 44;
    type line_t is array (0 to LEN - 1) of std_logic_vector(7 downto 0);

    function hex(n : std_logic_vector(3 downto 0)) return std_logic_vector is
    begin
        if unsigned(n) < 10 then
            return std_logic_vector(to_unsigned(48, 8) + unsigned(n));
        else
            return std_logic_vector(to_unsigned(55, 8) + unsigned(n));
        end if;
    end function;

    signal ln      : line_t;
    signal idx     : integer range 0 to LEN := LEN;
    signal bitn    : integer range 0 to 9 := 0;
    signal timer   : integer range 0 to BIT_T := 0;
    signal tick  : integer range 0 to PERIOD_T := 0;
    signal shreg   : std_logic_vector(9 downto 0) := (others => '1');
    signal busy    : std_logic := '0';
    signal tx_r    : std_logic := '1';
begin
    tx <= tx_r;

    process(clk)
    begin
        if rising_edge(clk) then
            if tick = PERIOD_T - 1 then
                tick <= 0;
                if idx = LEN then
                    ln  <= (x"41", x"54", x"20", x"62", x"3D", hex(b(7 downto 4)), hex(b(3 downto 0)),
                            x"20", x"73", x"3D", hex(s(7 downto 4)), hex(s(3 downto 0)),
                            x"20", x"63", x"3D", hex(c(7 downto 4)), hex(c(3 downto 0)), x"20", x"78", x"3D",
                            hex(x(87 downto 84)), hex(x(83 downto 80)), hex(x(79 downto 76)), hex(x(75 downto 72)), hex(x(71 downto 68)), hex(x(67 downto 64)), hex(x(63 downto 60)), hex(x(59 downto 56)),
                            hex(x(55 downto 52)), hex(x(51 downto 48)), hex(x(47 downto 44)), hex(x(43 downto 40)), hex(x(39 downto 36)), hex(x(35 downto 32)), hex(x(31 downto 28)), hex(x(27 downto 24)), hex(x(23 downto 20)), hex(x(19 downto 16)), hex(x(15 downto 12)), hex(x(11 downto 8)), hex(x(7 downto 4)), hex(x(3 downto 0)), x"0D", x"0A");
                    idx <= 0;
                end if;
            else
                tick <= tick + 1;
            end if;

            if busy = '0' then
                tx_r <= '1';
                if idx < LEN then
                    shreg <= '1' & ln(idx) & '0';
                    idx   <= idx + 1;
                    busy  <= '1';
                    bitn  <= 0;
                    timer <= 0;
                end if;
            else
                tx_r <= shreg(bitn);
                if timer = BIT_T - 1 then
                    timer <= 0;
                    if bitn = 9 then
                        busy <= '0';
                    else
                        bitn <= bitn + 1;
                    end if;
                else
                    timer <= timer + 1;
                end if;
            end if;
        end if;
    end process;
end architecture;
