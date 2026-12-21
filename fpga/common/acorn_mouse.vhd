-- acorn_mouse.vhd: a PS/2 mouse made from the Pico's mouse reports, for acorn-tango (the Beeb's and Master's AMX mouse).
--
-- FPGA-Companion sends each USB (or Bluetooth) mouse report, and a pad's stick when it is mapped as a mouse, as
-- buttons, dx, dy (signed, y down: acorn_hid.vhd). The movement is added up here; whenever the host has reporting on
-- and the sender is free, it goes out as one standard 3-byte packet (at most 255 per axis, the rest in the next one):
--   byte 0: 0 0 ysign xsign 1 middle right left, byte 1: x, byte 2: y (PS/2's y is up, so the Pico's dy is negated)
-- A packet is also sent when the buttons change. ps2_dev.vhd (MOUSE) answers the host's commands.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_mouse is
    generic (
        CLK_HZ : integer := 27_000_000
    );
    port (
        clk       : in  std_logic;
        btn       : in  std_logic_vector(2 downto 0);    -- left, right, middle
        dx        : in  std_logic_vector(7 downto 0);
        dy        : in  std_logic_vector(7 downto 0);
        stb       : in  std_logic;
        host_clk  : in  std_logic := '1';
        host_data : in  std_logic := '1';
        ps2_clk   : out std_logic;
        ps2_data  : out std_logic
    );
end entity;

architecture rtl of acorn_mouse is
    constant LIM : integer := 1023;
    signal acc_x, acc_y : integer range -LIM to LIM := 0;
    signal buttons      : std_logic_vector(2 downto 0) := (others => '0');
    signal sent_btn     : std_logic_vector(2 downto 0) := (others => '0');
    signal pkt          : std_logic_vector(23 downto 0) := (others => '0');   -- next byte in the low 8 bits
    signal left         : integer range 0 to 3 := 0;                         -- bytes of pkt still to send
    signal take, en     : std_logic;
    signal valid        : std_logic;

    function clip(v : integer; m : integer) return integer is
    begin
        if v > m then return m; elsif v < -m then return -m; else return v; end if;
    end function;
begin

    dev : entity work.ps2_dev
        generic map (CLK_HZ => CLK_HZ, MOUSE => true)
        port map (
            clk       => clk,
            byte      => pkt(7 downto 0),
            valid     => valid,
            take      => take,
            host_clk  => host_clk,
            host_data => host_data,
            ps2_clk   => ps2_clk,
            ps2_data  => ps2_data,
            enabled   => en
        );

    valid <= '1' when left /= 0 else '0';

    process(clk)
        variable x, y, sx, sy : integer;
        variable vx, vy       : signed(8 downto 0);
        variable head         : std_logic_vector(7 downto 0);
        variable b            : std_logic_vector(2 downto 0);
    begin
        if rising_edge(clk) then
            x := acc_x;
            y := acc_y;
            b := buttons;
            if stb = '1' then
                b := btn;
                x := clip(x + to_integer(signed(dx)), LIM);
                y := clip(y - to_integer(signed(dy)), LIM);
            end if;

            if take = '1' then
                pkt  <= x"00" & pkt(23 downto 8);
                left <= left - 1;
            elsif left = 0 and en = '1' and (x /= 0 or y /= 0 or b /= sent_btn) then
                sx := clip(x, 255);
                sy := clip(y, 255);
                vx   := to_signed(sx, 9);
                vy   := to_signed(sy, 9);
                head := "00" & vy(8) & vx(8) & '1' & b(2) & b(1) & b(0);
                pkt  <= std_logic_vector(vy(7 downto 0)) & std_logic_vector(vx(7 downto 0)) & head;
                left     <= 3;
                sent_btn <= b;
                x := x - sx;
                y := y - sy;
            end if;

            if en = '0' then                 -- nothing piles up while the host isn't listening
                x := 0;
                y := 0;
            end if;
            acc_x   <= x;
            acc_y   <= y;
            buttons <= b;
        end if;
    end process;

end architecture;
