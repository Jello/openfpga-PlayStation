-- SPDX-License-Identifier: GPL-2.0-only
-- verify.py inserts the release reset and pause processes. The BIOS bus
-- intentionally offers no idle gap between completion and new issue.
-- Behavioural low W bits of the two psx_gpu_work_dsp.sv accumulators.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
entity psx_dsp_count is
    generic (W : integer := 20);
    port (clk, ena, load : in std_logic;
          step : in std_logic_vector(W-1 downto 0);
          value : out std_logic_vector(W-1 downto 0));
end entity;
architecture model of psx_dsp_count is
    signal sum : unsigned(W-1 downto 0) := (others=>'0');
begin
    process(clk) begin
        if rising_edge(clk) and ena='1' then
            if load='1' then sum <= unsigned(step);
            else sum <= sum + unsigned(step); end if;
        end if;
    end process;
    value <= std_logic_vector(sum);
end architecture;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb is
    generic (legacy : boolean := false; fast : std_logic := '1';
             delay : positive := 70; period : positive := 32;
             video_wait : natural := 0);
end entity;

architecture test of tb is
    signal clk1x, clk2x : std_logic := '1';
    signal toggle, sampled, clk2xIndex : std_logic := '0';
    signal reset, reset_in, reset_intern, reset_exe, ss_reset : std_logic := '0';
    signal cpu_boot_hold, cpu_reset_local, cpu_rst, ss_force_ok, ss_force_seen : std_logic := '0';
    signal ce, pausing, pausingSS, cpuPaused, memory_service_ce : std_logic := '0';
    signal savestate_busy, savestate_pause, SS_idle, Pause_Idle, isPaused : std_logic;
    signal pause, pauseCD, memcard1_pause, memcard2_pause : std_logic := '0';
    signal canDMA, dmaRequest, dmaOn, dmaPrioRequest, memMuxIdle, memMuxBusFree : std_logic := '0';
    signal allowunpause, stallNext, request, system_ready : std_logic := '0';
    signal wr : std_logic_vector(16 downto 0);
    signal adr : unsigned(18 downto 0);
    signal data : std_logic_vector(31 downto 0);
    signal rd, we, ready, ram_done, spu_req, spu_done, spu_rnw : std_logic := '0';
    signal ddr_addr : std_logic_vector(25 downto 0);
    signal ddr_data : std_logic_vector(63 downto 0);
    signal byte_en : std_logic_vector(7 downto 0);
    signal spu_addr : std_logic_vector(18 downto 0);
    signal spu_data : std_logic_vector(15 downto 0);
    signal remain : natural := 0;
    signal headers, vram, spu, scratch, mainram, issued : natural := 0;
begin
    clk1x <= not clk1x after 15 ns;
    clk2x <= not clk2x after 7500 ps;
    process(clk1x) begin
        if rising_edge(clk1x) then toggle <= not toggle; end if;
    end process;
    process(clk2x) begin
        if rising_edge(clk2x) then
            sampled <= toggle;
            clk2xIndex <= not (sampled xor toggle);
        end if;
    end process;

    -- EXTRACTED_RTL

    dut : entity work.savestates
        generic map (FASTSIM=>fast, Softmap_SaveState_ADDR=>58720256)
        port map (
            clk1x=>clk1x, clk2x=>clk2x, clk2xIndex=>clk2xIndex, ce=>ce,
            reset_in=>reset_in, reset_out=>reset_intern, ss_reset=>ss_reset,
            hps_busy=>'0', loadExe=>'0', load_done=>open, validSStates=>open,
            savestate_number=>0, increaseSSHeaderCount=>'0', save=>'0', load=>'0',
            savestate_address=>0, savestate_busy=>savestate_busy, SS_idle=>SS_idle,
            system_paused=>pausingSS, savestate_pause=>savestate_pause,
            ddr3_savestate=>open, useSPUSDRAM=>'1',
            SS_DataWrite=>data, SS_Adr=>adr, SS_wren=>wr, SS_rden=>open,
            sdram_done=>ram_done, loading_savestate=>open, saving_savestate=>open,
            ddr3_BUSY=>'0', ddr3_DOUT=>(others=>'0'), ddr3_DOUT_READY=>ready,
            ddr3_BURSTCNT=>open, ddr3_ADDR=>ddr_addr, ddr3_DIN=>ddr_data,
            ddr3_BE=>byte_en, ddr3_WE=>we, ddr3_RD=>rd,
            ram_done=>ram_done, ram_data=>(others=>'0'),
            SS_SPURAM_dataWrite=>spu_data, SS_SPURAM_Adr=>spu_addr,
            SS_SPURAM_request=>spu_req, SS_SPURAM_rnw=>spu_rnw,
            SS_SPURAM_dataRead=>(others=>'0'), SS_SPURAM_done=>spu_done);

    -- Finite residual traffic, including across a warm reset. Once a
    -- request is accepted it finishes even if the processor is held.
    SS_idle <= system_ready;
    Pause_Idle <= system_ready;
    memMuxIdle <= '1' when remain=0 else '0';
    request <= ce and not cpu_rst and memMuxIdle;
    stallNext <= request;
    process(clk1x) begin
        if rising_edge(clk1x) then
            if remain>0 then
                remain <= remain-1;
            elsif request='1' then
                remain <= period-1;
                issued <= issued+1;
            end if;
            if wr(12)='1' or wr(16)='1' then
                assert ce='0' and cpu_rst='1'
                    report "clear with live CPU" severity failure;
                -- The scratch write has a dedicated enable. Main memory
                -- additionally requires the memory service clock enable.
                assert wr(16)='0' or memory_service_ce='1'
                    report "RAM clear without memory service" severity failure;
                assert data=x"00000000" report "nonzero clear" severity failure;
                if wr(12)='1' then
                    assert to_integer(adr)=scratch mod 256 report "scratch address" severity failure;
                    scratch <= scratch+1;
                else
                    assert to_integer(adr)=mainram mod 524288 report "main RAM address" severity failure;
                    mainram <= mainram+1;
                end if;
            end if;
            ram_done <= wr(16);
            spu_done <= spu_req;
            if spu_req='1' then
                assert cpu_rst='1' and spu_rnw='0' and spu_data=x"0000" and
                    unsigned(spu_addr)=2*(spu mod 262144) report "SPU clear" severity failure;
                spu <= spu+1;
            end if;
        end if;
    end process;
    process(clk2x) begin
        if rising_edge(clk2x) then
            ready <= rd;
            if rd='1' then
                assert unsigned(ddr_addr)=58720256+(headers mod 4)*1048576
                    report "header address" severity failure;
                headers <= headers+1;
            end if;
            if we='1' then
                assert cpu_rst='1' and unsigned(ddr_addr)=2*(vram mod 131072)
                    and unsigned(ddr_data)=0 and byte_en=x"ff" report "VRAM clear" severity failure;
                vram <= vram+1;
            end if;
        end if;
    end process;

    process
        variable retries, mark, accepted, wait_cycles : natural;
        procedure tick is begin wait until falling_edge(clk1x); end;
    begin
        for pass in 1 to 2 loop
            reset <= '1';
            system_ready <= '0';
            allowunpause <= '1';
            for i in 1 to 5 loop tick; end loop;
            mark := issued;
            retries := 0;
            accepted := 0;
            reset <= '0';
            for age in 1 to delay + period + 2600 loop
                tick;
                if age=delay then system_ready <= '1'; end if;
                if reset_intern='1' and age>20 then retries := retries+1; end if;
                if not legacy then
                    assert issued=mark and cpu_rst='1' report "CPU active before pause" severity failure;
                end if;
                if pausingSS='1' then
                    assert age>delay and remain=0 and ce='0' report "unsafe pause" severity failure;
                    accepted := age;
                    exit;
                end if;
            end loop;
            if legacy then
                assert accepted=0 and retries>=4 and issued>mark+5 and savestate_busy='1'
                    report "control missed repeated resets" severity failure;
                report "CONTROL retries=" & natural'image(retries);
                stop;
            end if;
            assert accepted>0 and accepted<=delay+period+12 report "pause timeout" severity failure;
            if delay<480 and period<=32 then
                assert retries=0 report "unexpected retry" severity failure;
            end if;
            allowunpause <= '0';
            wait_cycles := 0;
            while savestate_busy='1' loop
                assert cpu_rst='1' and issued=mark report "CPU active during clear" severity failure;
                assert ss_force_ok='0' report "premature forced trap" severity failure;
                tick;
                wait_cycles := wait_cycles+1;
                assert wait_cycles<7000000 report "clear timeout" severity failure;
            end loop;
            assert cpu_rst='1' report "gap before final reset" severity failure;
            -- The final 1x write can still be asserted when the 2x
            -- sequencer has reached IDLE. Sample after its capture edge.
            tick;
            assert headers=4*pass and scratch=256*pass report "header or scratch count " &
                natural'image(headers) & " " & natural'image(scratch) severity failure;
            if fast='0' then
                assert mainram=524288*pass and vram=131072*pass and spu=262144*pass
                    report "bulk clear counts" severity failure;
            end if;
            for i in 1 to video_wait loop
                tick;
                assert ce='0' and issued=mark report "video barrier" severity failure;
            end loop;
            allowunpause <= '1';
            for i in 1 to 12 loop tick; exit when issued>mark; end loop;
            assert issued=mark+1 and cpu_rst='0' and ss_force_ok='1'
                report "CPU or forced trap did not resume" severity failure;
            report "PASS pass=" & integer'image(pass) & " pause=" & natural'image(accepted)
                & " scratch=" & natural'image(scratch) & " main=" & natural'image(mainram)
                & " vram=" & natural'image(vram) & " spu=" & natural'image(spu);
        end loop;
        stop;
    end process;
end architecture;
