-- acorn_mouse_tb.vhd: our PS/2 mouse (acorn_mouse.vhd) against the Beeb core's own AMX mouse controller (upstream's
-- ps2interface + quadrature_controller, as bbc_micro_core.vhd wires them), at the Beeb's 48 MHz.
-- The controller resets the mouse, knocks for a wheel mouse, enables it; then one report (right 10, down 5, left
-- button) must come out as 10 quadrature steps on X (A leading), 5 on Y (B leading: PS/2 y is up) and the left button.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_mouse_tb is
end entity;

architecture sim of acorn_mouse_tb is
    constant T : time := 20.833 ns;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal done : boolean := false;

    signal btn : std_logic_vector(2 downto 0) := "000";
    signal dx, dy : std_logic_vector(7 downto 0) := x"00";
    signal stb : std_logic := '0';

    signal line_clk, line_data, host_clk, host_data : std_logic;
    signal tx_data, rx_data : std_logic_vector(7 downto 0);
    signal write, read, err : std_logic;
    signal x_a, x_b, y_a, y_b, left, middle, right : std_logic;
    signal xa_n, xb_n, ya_n, yb_n : integer := 0;
    signal x_order, y_order : string(1 to 1) := " ";
begin
    clk <= not clk after T / 2 when not done;

    dut : entity work.acorn_mouse
        generic map (CLK_HZ => 48_000_000)
        port map (clk => clk, btn => btn, dx => dx, dy => dy, stb => stb,
                  host_clk => host_clk, host_data => host_data, ps2_clk => line_clk, ps2_data => line_data);

    host : entity work.ps2interface
        generic map (MainClockSpeed => 48_000_000)
        port map (ps2_clk => line_clk, ps2_clk_out => host_clk, ps2_data => line_data, ps2_data_out => host_data,
                  clk => clk, rst => rst, tx_data => tx_data, write => write, rx_data => rx_data, read => read,
                  busy => open, err => err, dom_debug => open);

    ctl : entity work.quadrature_controller
        port map (clk => clk, rst => rst, read => read, err => err, rx_data => rx_data, write => write, tx_data => tx_data,
                  x_a => x_a, x_b => x_b, y_a => y_a, y_b => y_b, left => left, middle => middle, right => right);

    -- count the quadrature edges, note which line moved first
    process(x_a, x_b, y_a, y_b)
    begin
        if x_a'event and now > 0 ns then xa_n <= xa_n + 1; if x_order = " " then x_order <= "A"; end if; end if;
        if x_b'event and now > 0 ns then xb_n <= xb_n + 1; if x_order = " " then x_order <= "B"; end if; end if;
        if y_a'event and now > 0 ns then ya_n <= ya_n + 1; if y_order = " " then y_order <= "A"; end if; end if;
        if y_b'event and now > 0 ns then yb_n <= yb_n + 1; if y_order = " " then y_order <= "B"; end if; end if;
    end process;

    -- what goes over the PS/2 line, as bytes
    process(clk)
    begin
        if rising_edge(clk) then
            if read = '1' then report "mouse -> host " & to_hstring(rx_data); end if;
            if write = '1' then report "host -> mouse " & to_hstring(tx_data); end if;
            if err = '1' then report "host: error" severity warning; end if;
        end if;
    end process;

    process
    begin
        wait for 1 us;
        rst <= '0';
        wait for 60 ms;                       -- the controller's start-up conversation
        wait until rising_edge(clk);
        btn <= "001"; dx <= std_logic_vector(to_signed(10, 8)); dy <= std_logic_vector(to_signed(5, 8)); stb <= '1';
        wait until rising_edge(clk);
        stb <= '0';
        wait for 60 ms;                       -- 10 steps of about 2.7 ms
        report "X: " & integer'image(xa_n) & " A / " & integer'image(xb_n) & " B edges, first " & x_order &
               "; Y: " & integer'image(ya_n) & " A / " & integer'image(yb_n) & " B edges, first " & y_order &
               "; left " & std_logic'image(left) & " right " & std_logic'image(right);
        assert xa_n = 10 and xb_n = 10 and x_order = "A" report "X wrong" severity error;
        assert ya_n = 5 and yb_n = 5 and y_order = "B" report "Y wrong" severity error;
        assert left = '0' and right = '1' and middle = '1' report "buttons wrong" severity error;
        -- button up again
        wait until rising_edge(clk);
        btn <= "000"; dx <= x"00"; dy <= x"00"; stb <= '1';
        wait until rising_edge(clk);
        stb <= '0';
        wait for 10 ms;
        assert left = '1' report "left button stuck" severity error;
        report "PASS" severity note;
        done <= true;
        wait;
    end process;
end architecture;
