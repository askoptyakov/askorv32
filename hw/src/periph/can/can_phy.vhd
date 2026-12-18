-- SPDX-License-Identifier: Apache-2.0
-- Flatten the noasic CAN record ports at the mixed-language boundary.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.can_pkg.all;
use work.can_controller_pkg.all;

entity askorv_can_phy is
    port (
        clk, reset : in std_logic;
        tx : out std_logic;
        rx : in std_logic;
        timing : in std_logic_vector(16 downto 0);
        mode : in std_logic_vector(1 downto 0);
        tx_id : in std_logic_vector(31 downto 0);
        tx_dlc : in std_logic_vector(3 downto 0);
        tx_data : in std_logic_vector(63 downto 0);
        tx_valid : in std_logic;
        tx_done : out std_logic;
        rx_id : out std_logic_vector(31 downto 0);
        rx_dlc : out std_logic_vector(3 downto 0);
        rx_data : out std_logic_vector(63 downto 0);
        rx_valid : out std_logic;
        events : out std_logic_vector(6 downto 0);
        error_status : out std_logic_vector(18 downto 0)
    );
end entity;

architecture rtl of askorv_can_phy is
    signal cfg : t_can_controller_config;
    signal tm, rm : t_can_msg;
    signal status : t_can_controller_status;
    signal irq : t_can_controller_interrupt;
begin
    cfg.prescaler <= unsigned(timing(7 downto 0));
    cfg.tseg1 <= unsigned(timing(11 downto 8));
    cfg.tseg2 <= unsigned(timing(14 downto 12));
    cfg.sjw <= unsigned(timing(16 downto 15));
    cfg.testmode <= unsigned(mode);
    tm.id <= unsigned(tx_id(28 downto 0)) when tx_id(30) = '1' else shift_left(resize(unsigned(tx_id(10 downto 0)), 29), 18);
    tm.ide <= tx_id(30);
    tm.rtr <= tx_id(31);
    tm.dlc <= unsigned(tx_dlc);
    rx_id <= rm.rtr & rm.ide & '0' & std_logic_vector(rm.id) when rm.ide = '1'
             else rm.rtr & '0' & "0000000000000000000" & std_logic_vector(rm.id(28 downto 18));
    rx_dlc <= std_logic_vector(rm.dlc);
    gen_bytes : for b in 0 to 7 generate
        tm.data(63-8*b downto 56-8*b) <= tx_data(8*b+7 downto 8*b);
        rx_data(8*b+7 downto 8*b) <= rm.data(63-8*b downto 56-8*b);
    end generate;
    events <= irq.overload & irq.arb_loss & irq.ack_error & irq.form_error &
              irq.crc_error & irq.stuff_error & irq.bit_error;
    error_status <= std_logic_vector(status.error_state) & std_logic_vector(status.tx_error_count) &
                    std_logic_vector(status.rx_error_count);
    core : entity work.can_controller
        port map(i_clk=>clk, i_reset=>reset, i_config=>cfg, i_tx_msg=>tm,
                 i_tx_msg_valid=>tx_valid, o_tx_msg_ready=>tx_done,
                 o_rx_msg=>rm, o_rx_msg_valid=>rx_valid, o_status=>status,
                 o_interrupt=>irq, o_can_tx=>tx, i_can_rx=>rx, o_debug=>open);
end architecture;
