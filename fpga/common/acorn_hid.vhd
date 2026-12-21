-- acorn_hid.vhd: the HID target (SPI target 1) of the FPGA-Companion link, for acorn-tango.
--
-- Commands as MiSTle's hid.v:
--   CMD 0  version: 01 00
--   CMD 1  keyboard: HID code (bit 7 = release), a filler byte, then the PS/2 Set-2 bytes for that key
--          (FPGA-Companion's ps2helper.c). The PS/2 bytes go into a FIFO for the PS/2 keyboard sender.
--   CMD 2  mouse: buttons (bit 0 left, 1 right, 2 middle), dx, dy (signed, y down), [wheel]: to acorn_mouse.vhd
--   CMD 3  joystick: device (0/1), state (bit 0 right, 1 left, 2 down, 3 up, 4 fire, 5 fire 2; 1 = pressed),
--          then analog x/y and extra buttons (ignored)
--   CMD 4  read the DB9 ports: 00, fire2 fire up down left right of port A (1 = pressed)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acorn_hid is
    port (
        clk            : in  std_logic;
        data_in_strobe : in  std_logic;
        data_in_start  : in  std_logic;
        data_in        : in  std_logic_vector(7 downto 0);
        data_out       : out std_logic_vector(7 downto 0);

        db9_a          : in  std_logic_vector(5 downto 0);   -- in the Pico's bit order, 1 = pressed

        -- PS/2 bytes for the keyboard sender
        kbd_byte       : out std_logic_vector(7 downto 0);
        kbd_valid      : out std_logic;                      -- a byte is waiting
        kbd_take       : in  std_logic;                      -- the sender took it

        -- the mouse: one pulse per report
        mouse_btn      : out std_logic_vector(2 downto 0);
        mouse_dx       : out std_logic_vector(7 downto 0);
        mouse_dy       : out std_logic_vector(7 downto 0);
        mouse_stb      : out std_logic;

        joystick0      : out std_logic_vector(7 downto 0);   -- the Pico's pads, 1 = pressed
        joystick1      : out std_logic_vector(7 downto 0)
    );
end entity;

architecture rtl of acorn_hid is
    signal state   : unsigned(3 downto 0) := (others => '0');
    signal command : std_logic_vector(7 downto 0) := (others => '0');
    signal device  : std_logic_vector(7 downto 0) := (others => '0');
    signal dout    : std_logic_vector(7 downto 0) := (others => '0');
    signal joy0    : std_logic_vector(7 downto 0) := (others => '0');
    signal joy1    : std_logic_vector(7 downto 0) := (others => '0');

    -- 16-byte FIFO: a key is at most 8 bytes (Pause), so two keys fit even if the sender is busy
    type fifo_t is array (0 to 15) of std_logic_vector(7 downto 0);
    signal fifo    : fifo_t;
    signal wr_ptr  : unsigned(3 downto 0) := (others => '0');
    signal rd_ptr  : unsigned(3 downto 0) := (others => '0');
    signal count   : unsigned(4 downto 0) := (others => '0');
    signal m_btn   : std_logic_vector(2 downto 0) := (others => '0');
    signal m_dx    : std_logic_vector(7 downto 0) := (others => '0');
    signal m_dy    : std_logic_vector(7 downto 0) := (others => '0');
    signal m_stb   : std_logic := '0';
    signal push    : std_logic;
    signal pop     : std_logic;
begin

    data_out  <= dout;
    mouse_btn <= m_btn;
    mouse_dx  <= m_dx;
    mouse_dy  <= m_dy;
    mouse_stb <= m_stb;
    joystick0 <= joy0;
    joystick1 <= joy1;

    push <= '1' when data_in_strobe = '1' and data_in_start = '0' and command = x"01" and state >= 2
                     and count /= 16 else '0';
    pop  <= '1' when kbd_take = '1' and count /= 0 else '0';

    kbd_byte  <= fifo(to_integer(rd_ptr));
    kbd_valid <= '1' when count /= 0 else '0';

    process(clk)
    begin
        if rising_edge(clk) then
            m_stb <= '0';
            if push = '1' then
                fifo(to_integer(wr_ptr)) <= data_in;
                wr_ptr <= wr_ptr + 1;
            end if;
            if pop = '1' then
                rd_ptr <= rd_ptr + 1;
            end if;
            if push = '1' and pop = '0' then
                count <= count + 1;
            elsif push = '0' and pop = '1' then
                count <= count - 1;
            end if;

            if data_in_strobe = '1' then
                if data_in_start = '1' then
                    state   <= (others => '0');
                    command <= data_in;
                    dout    <= x"00";
                else
                    if state /= 15 then
                        state <= state + 1;
                    end if;
                    case command is
                        when x"00" =>
                            if state = 0 then dout <= x"01"; end if;
                            if state = 1 then dout <= x"00"; end if;
                        when x"02" =>
                            if state = 0 then m_btn <= data_in(2 downto 0); end if;
                            if state = 1 then m_dx <= data_in; end if;
                            if state = 2 then m_dy <= data_in; m_stb <= '1'; end if;
                        when x"03" =>
                            if state = 0 then device <= data_in; end if;
                            if state = 1 then
                                if device = x"00" then joy0 <= data_in; end if;
                                if device = x"01" then joy1 <= data_in; end if;
                            end if;
                        when x"04" =>
                            dout <= "00" & db9_a;
                        when others =>
                            null;
                    end case;
                end if;
            end if;
        end if;
    end process;

end architecture;
