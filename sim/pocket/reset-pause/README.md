<!-- SPDX-License-Identifier: GPL-2.0-only -->
# Defer BIOS fetches until the reset clear finishes

On a Pocket reset the guest memory clear waits for the console to pause.
An uncached BIOS fetch can keep the CPU and memory multiplexer from
becoming idle together. The reset sequencer retries after 1,024 ticks
of `clk2x`. In a full-system simulation I saw the BIOS PC advance,
return to `BFC00000` and repeat before the clear finally started.
Movement of the PC alone is insufficient evidence of a successful launch.

## Try the change

Use Python 3.10+ and GHDL with VHDL 2008. From the repository root,
point `SRC` at the unpacked [0.6.5 source archive](https://github.com/GuardianSoul/openfpga-PlayStation/releases/tag/v0.6.5)
containing `project/` and `repo/`. The control regression uses no game,
BIOS or memory card.

```sh
SRC=/path/to/GuardianSoul.PlayStation_0.6.5_2026-12-25_source
python3 -B sim/pocket/reset-pause/verify.py "$SRC"
python3 -B sim/pocket/reset-pause/verify.py "$SRC" --full
python3 -B scripts/prepare_pocket_reset_pause.py "$SRC" /tmp/reset-pause
```

Preparation writes a **new** directory. Open `project/apf_top.qpf` in
that copy. The optional `--jobs 1 --seed 3` arguments override the Quartus
processor count and seed. The default settings and SDC stay intact.

## How the hold works

The prepared release specializes `savestates.vhd` to reset clearing.
It pins its native save, load and executable inputs low. APF snapshots
use a separate CPU trap. The transformation requires that specialized
sequencer. It must never turn a runtime save request into a CPU reset.

The wrapper samples `reset_in or savestate_busy` on `clk1x`.
The existing registered `reset_in` covers the gap on entry, before
the 2× state machine raises busy. The CPU sees that hold ORed with
`reset_intern`. At the end of the clear, `reset_intern` supplies the
normal final reset as the local hold falls. This leaves the existing
pause conditions, watchdog, RAM enables, SPU, graphics, forced-trap
gate and BIOS wait settings intact. Check timing into the added
register from both clock domains and through its fan-out to the CPU
after fitting.

## What the tests cover

The bench extracts the actual reset and pause processes and CPU reset
connection from the project. It runs the release sequencer alongside
a model of both DSP counters, a modeled peripheral idle input and a bus
that requests another instruction as soon as the previous one finishes.
That deliberately demanding bus model makes the original circuit retry
at least four times. It does not predict how often a game or the FPGA
will encounter the same alignment.

Eight timing profiles each run a cold and a warm reset. They include
an in-flight read, different idle delays, delayed video unpause and a
delay beyond a watchdog interval. Four deliberately broken versions
must fail. The quick profiles exercise the header scan and scratchpad
clear. The full profile also checks the complete addresses, data,
masks and counts of the sound, video and main-memory clear requests.
The test observes the release of the forced-trap gate. It does not
run a saved game, model analog RAM timing or establish a cause for
any reported hardware failure.
