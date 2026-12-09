#!/usr/bin/env python3
"""Exercise emitted allocation boundaries and the scanner's graph semantics."""
import os
from pathlib import Path
import resource
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MERE = os.environ.get('MERE', str(ROOT / '_build/default/bin/mere.exe'))
CC = os.environ.get('CC', 'clang')

def main():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    with tempfile.TemporaryDirectory(prefix='mere-allocation-bounds-') as directory:
        temp = Path(directory)
        source = temp / 'probe.mere'
        source.write_text('let values = vec_new (); let _ = vec_push values 1;\n'
                          'let entries = map_new (); let _ = map_set entries "key" values;\n'
                          'let root = coro_root ();\n'
                          'let c = coro_new (fn _me -> fn (_u: unit) -> coro_exit root ());\n'
                          'let _ = coro_switch c; ()\n')
        for library in (False, True):
            runtime = subprocess.check_output([MERE] + (['--lib-instance'] if library else []) +
                                              ['-c', str(source)], text=True, timeout=60)
            for old_window in (False, True):
                text = runtime
                if old_window:
                    marker = 'if (e > allocation_end) e = allocation_end;'
                    assert text.count(marker) == 1
                    text = text.replace(marker, 'if (e > used) e = used;')
                (temp / 'runtime.c').write_text(text)
                for mode in (('O2',) if old_window else ('O2', 'sanitized')):
                    flags = ['-O2'] if mode == 'O2' else ['-O1', '-g', '-fsanitize=address,undefined',
                                                        '-fno-sanitize-recover=all']
                    binary = temp / 'probe'
                    subprocess.run([CC, *flags, '-w', '-pthread', '-I', str(temp),
                                    str(ROOT / 'test/coro/allocation_bounds_contract.c'), '-lm',
                                    '-o', str(binary)], check=True, timeout=90)
                    result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60,
                                            env=dict(os.environ, ASAN_OPTIONS='detect_leaks=0',
                                                     UBSAN_OPTIONS='halt_on_error=1'))
                    if old_window:
                        assert result.returncode and 'scanner crossed into adjacent allocation' in result.stderr, result
                    else:
                        assert result.returncode == 0 and result.stdout == 'allocation bounds contracts passed\n', result
            print(('library' if library else 'executable') + ': allocation bounds O2/ASan/UBSan passed; old window caught', flush=True)

if __name__ == '__main__':
    main()
