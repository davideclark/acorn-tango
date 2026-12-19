-- sr165_emu.vhd: stands in for the TangNano20K Dock's 74LV165 chain (joysticks + config jumpers), for acorn-tango.
--
-- The cores' shift_register.vhd drives js_load_n and js_clk (phi2) and samples js_data on each falling edge of
-- js_clk. Like the real chips, this loads while js_load_n is low and shifts on each rising edge of js_clk, so after a
-- frame the core's 17-bit sr_mirror equals img exactly (img(16) is sampled first).
-- img layout (Dock v1.00, chosen because it gives two independent joysticks; img(0) = '0' marks it):
--   img(16 downto 14) = jumper(2 downto 0)    img(13 downto 9) = joystick1 (fire, right, left, down, up)
--   img(8 downto 6)   = jumper(5 downto 3)    img(5 downto 1)  = joystick2       all active low
--   (v1.00 boards have no jumper 6/7: the cores read them as "11", i.e. off)

library ieee;
use ieee.std_logic_1164.all;

entity sr165_emu is
    generic (
        -- true: js_clk belongs to clk's domain and its edges are picked up by clk (Beeb, Master: clocking from phi2 there
        -- makes Gowin time it as a fast clock of its own). false: clocked by js_clk itself, whose half period at the
        -- Electron's top speed is under two cycles of its 27 MHz clk.
        SYNC_JS : boolean := false
    );
    port (
        clk       : in  std_logic;
        js_clk    : in  std_logic;
        js_load_n : in  std_logic;
        js_data   : out std_logic;
        img       : in  std_logic_vector(16 downto 0)
    );
end entity;

architecture rtl of sr165_emu is
    signal sr : std_logic_vector(16 downto 0) := (others => '1');
begin
    -- load is synchronous here: js_load_n is held low across a whole js_clk period, so one rising edge
    -- always falls inside it, and the first bit is out before the core's next falling-edge sample
    direct : if not SYNC_JS generate
        process(js_clk)
        begin
            if rising_edge(js_clk) then
                if js_load_n = '0' then
                    sr <= img;
                else
                    sr <= sr(15 downto 0) & '1';
                end if;
            end if;
        end process;
    end generate;

    synced : if SYNC_JS generate
        signal js_clk_s, js_clk_d : std_logic := '1';
    begin
        process(clk)
        begin
            if rising_edge(clk) then
                js_clk_s <= js_clk;
                js_clk_d <= js_clk_s;
                if js_clk_s = '1' and js_clk_d = '0' then
                    if js_load_n = '0' then
                        sr <= img;
                    else
                        sr <= sr(15 downto 0) & '1';
                    end if;
                end if;
            end if;
        end process;
    end generate;

    js_data <= sr(16);
end architecture;
