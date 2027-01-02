#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Keep the CPU in reset until Pocket 0.6.5 finishes the reset-only memory clear."""

import argparse
from pathlib import Path
import re
import shutil


TOP = 'dma-fresh-gate/psx_top.vhd'
SEQ = 'reset-seq-lean/savestates.vhd'


def once(s, a, b):
    if s.count(a) != 1:
        raise ValueError('Expected one ' + repr(a))
    return s.replace(a, b)


def transform(s, seq):
    if (
        "constant resetMode : std_logic := '1';" not in seq
        or "assert save = '0' and load = '0' and loadExe = '0'" not in seq
    ):
        raise ValueError('Expected the reset-only sequencer')
    if s.count('   icpu : entity work.cpu\n') != 1 or any(
        k in s.lower() for k in ('cpu_boot_hold', 'cpu_reset_local')
    ):
        raise ValueError('Unexpected CPU')
    k = "   signal reset_intern           : std_logic := '0';\n"
    s = once(
        s,
        k,
        k
        + """   signal cpu_boot_hold          : std_logic := '0';
   signal cpu_reset_local        : std_logic;
""",
    )
    k = '         reset_in <= reset or reset_exe;\n'
    s = once(
        s,
        k,
        k
        + """         -- The release sequencer only clears memory. Keep new BIOS
         -- fetches out of the pause handshake while the peripherals drain.
         -- reset_in bridges release to WAITPAUSE before busy asserts.
         cpu_boot_hold <= reset_in or savestate_busy;
""",
    )
    k = '   icpu : entity work.cpu\n'
    s = once(s, k, "   cpu_reset_local <= reset_intern or cpu_boot_hold;\n\n" + k)
    a, b = s.split(k)
    before = '      reset             => reset_intern,\n      \n      TURBO             => turbo_comp_ff,'
    return a + k + once(b, before, before.replace('reset_intern', 'cpu_reset_local'))


def prepare(source, output, jobs=None, seed=None):
    project = source / 'project'
    if source.resolve() in output.resolve().parents or output.exists():
        raise ValueError('Choose a new output outside the input project')
    if any((project / name).exists() for name in ('db', 'incremental_db', 'output_files')):
        raise ValueError('Use the uncompiled 0.6.5 release project')
    settings = (project / 'apf_top.qsf').read_bytes().decode()
    for path in (SEQ, TOP):
        if settings.count(f'-name VHDL_FILE "{path}" -library work') != 1:
            raise ValueError("Expected the 0.6.5 VHDL assignment for " + path)
    for option, number in [('NUM_PARALLEL_PROCESSORS', jobs), ('SEED', seed)]:
        if number is not None:
            key = f'set_global_assignment -name {option} '
            settings, n = re.subn(rf'^{key}[0-9]+$', key + str(number), settings, flags=re.MULTILINE)
            if n != 1 or number < 1:
                raise ValueError("Invalid " + option + " assignment")
    updated = transform((project / TOP).read_bytes().decode(), (project / SEQ).read_text())
    shutil.copytree(source, output)
    (output / 'project' / TOP).write_bytes(updated.encode())
    if jobs is not None or seed is not None:
        (output / 'project/apf_top.qsf').write_bytes(settings.encode())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path, help='Unpacked release with project/ and repo/')
    parser.add_argument('output', type=Path, help='Destination for a new project')
    parser.add_argument('--jobs', type=int, help='Optional Quartus processor count')
    parser.add_argument('--seed', type=int, help='Optional fitter seed')
    args = parser.parse_args()
    prepare(args.source, args.output, args.jobs, args.seed)
