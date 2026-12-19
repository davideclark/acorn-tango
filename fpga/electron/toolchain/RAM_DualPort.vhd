-- RAM_DualPort.vhd: acorn-tango's stand-in for the Electron's src/common/RAM/RAM_DualPort.vhd (same entity).
-- Gowin 1.9.12 maps upstream's shared-variable version (and an explicit write-through) to the block RAM's
-- read-before-write mode, which a dual-port block RAM here doesn't support (PA2122). This is the "normal" mode
-- instead: during a write the port's output keeps its previous value, the only difference from upstream; the CPU
-- doesn't use the data read in its own write cycle. Swapped in by fpga/build_core.sh, in every build.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity RAM_DualPort is
    generic (
        DEPTH : integer;
        AWIDTH : integer;
        DWIDTH : integer
        );
    port (
        clka  : in  std_logic;
        wea   : in  std_logic := '0';
        addra : in  std_logic_vector(AWIDTH - 1 downto 0);
        dina  : in  std_logic_vector(DWIDTH - 1 downto 0) := (others => '0');
        douta : out std_logic_vector(DWIDTH - 1 downto 0);
        clkb  : in  std_logic;
        web   : in  std_logic := '0';
        addrb : in  std_logic_vector(AWIDTH - 1 downto 0);
        dinb  : in  std_logic_vector(DWIDTH - 1 downto 0) := (others => '0');
        doutb : out std_logic_vector(DWIDTH - 1 downto 0)
        );
end;

architecture behavioral of RAM_DualPort is
    type ram_type is array (0 to DEPTH - 1) of std_logic_vector(DWIDTH - 1 downto 0);
    shared variable RAM : ram_type;
begin

    process(clka)
    begin
        if rising_edge(clka) then
            if wea = '1' then
                RAM(to_integer(unsigned(addra))) := dina;
            else
                douta <= RAM(to_integer(unsigned(addra)));
            end if;
        end if;
    end process;

    process(clkb)
    begin
        if rising_edge(clkb) then
            if web = '1' then
                RAM(to_integer(unsigned(addrb))) := dinb;
            else
                doutb <= RAM(to_integer(unsigned(addrb)));
            end if;
        end if;
    end process;

end behavioral;
