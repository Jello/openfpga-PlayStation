#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Test the extracted release control path with continuous fetch demand."""

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parents[2] / 'scripts'))
from prepare_pocket_reset_pause import TOP, SEQ, prepare, once


def block(source, key):
    assert source.count(key) == 1, key
    first = source.index(key)
    return source[first : source.index('end process;', first) + len('end process;')]


def extract(project, patched):
    s = (project / TOP).read_text()
    reset = block(s, '   -- reset\n   process (clk1x)')
    pause = block(s, '   -- ce generation\n')
    start = s.index('   icpu : entity work.cpu\n')
    instance = s[start : s.index(');', start)]
    name = 'cpu_reset_local' if patched else 'reset_intern'
    assert instance.count('      reset             => ' + name + ',') == 1
    assert s.count('      system_paused           => pausingSS,') == 1
    glue = ''
    if patched:
        glue = '   cpu_reset_local <= reset_intern or cpu_boot_hold;'
        assert s.count(glue) == 1
    return '\n'.join((reset, pause, glue, '   cpu_rst <= ' + name + ';'))


def simulate(path, source, template, legacy, full=False, fault=None):
    body = extract(source, not legacy)
    if fault:
        body = once(body, *fault[:2])
    test = path / 'tb.vhd'
    test.write_text(once(template, '    -- EXTRACTED_RTL', body))

    def command(*args, expect=None):
        proc = subprocess.run(
            ['ghdl', *args],
            cwd=path,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=3600,
        )
        if (proc.returncode != 0) != (expect is not None) or (expect and expect not in proc.stdout):
            print(proc.stdout[-2000:])
            raise RuntimeError('GHDL failed check ' + str(args))
        return proc.stdout

    command('-a', '--std=08', str(source / SEQ), 'tb.vhd')
    command('-e', '--std=08', 'tb')
    profiles = (
        [(70, 32, 0)]
        if legacy or fault
        else [
            (70, 32, 0),
            (6, 2, 19),
            (69, 31, 1),
            (71, 33, 600),
            (499, 8, 8),
            (538, 31, 0),
            (1341, 128, 257),
            (10, 1300, 0),
        ]
    )
    for delay, period, video in profiles:
        cmd = [
            '-r',
            '--std=08',
            'tb',
            f'-glegacy={str(legacy).lower()}',
            f'-gdelay={delay}',
            f'-gperiod={period}',
            f'-gvideo_wait={video}',
            '--assert-level=error',
        ]
        out = command(*cmd, expect=fault[2] if fault else None)
        if fault:
            print('rejected', fault[2])
        elif legacy:
            assert 'CONTROL retries=' in out
            print('Control exercised four or more reset retries')
        else:
            assert 'PASS pass=2' in out
            print('PASS', delay, period, video)
    if full:
        out = command('-r', '--std=08', 'tb', "-gfast='0'", '--assert-level=error')
        assert 'main=1048576 vram=262144 spu=524288' in out
        print('PASS two complete reset sequences')


def main():
    if not __debug__:
        raise RuntimeError('Python assertions must be enabled')
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('source', type=Path)
    ap.add_argument('--full', action='store_true')
    args = ap.parse_args()
    source = args.source.resolve()
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        patched = work / 'modified'
        prepare(source, patched)
        template = (here / 'tb.vhd').read_text()
        simulate(work, source / 'project', template, True)
        simulate(work, patched / 'project', template, False, args.full)
        for fault in [
            (
                'cpu_boot_hold <= reset_in or savestate_busy;',
                'cpu_boot_hold <= reset_in;',
                'CPU active before pause',
            ),
            (
                'cpu_reset_local <= reset_intern or cpu_boot_hold;',
                'cpu_reset_local <= reset_intern or (cpu_boot_hold and not rd);',
                'CPU active during clear',
            ),
            (
                'cpu_boot_hold <= reset_in or savestate_busy;',
                "cpu_boot_hold <= '1';",
                'CPU or forced trap did not resume',
            ),
            ('and stallNext = \'0\' and SS_idle = \'1\'', 'and stallNext = \'0\'', 'unsafe pause'),
        ]:
            simulate(work, patched / 'project', template, False, fault=fault)
        print('PASS reset acquisition checks')


if __name__ == '__main__':
    main()
