"""真实 native 读取合成 Mach-O；不执行待分析镜像，不把夹具当作真机证据。

新文件，无旧版本可备份。结构地址独立生成，重点覆盖真实大 classlist 和读取预算。
"""
import os
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest

from native_test_batch import _run_process

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
from device_collection_sources.technical_macho import parse_layout

BASE = 0x100000000
OWNER = 'JDImageCache'
METHODS = (
    ('sharedImageCache', True, '@16@0:8'),
    ('storeImage:imageData:forKey:toDisk:completion:', False, 'v56@0:8@16@24@32B40@?48'),
    ('storeImageDataToDisk:forKey:', False, 'v32@0:8@16@24'),
)
MAGIC = b'CKDYN01\0'


def _align(value, alignment=16):
    return (value + alignment - 1) // alignment * alignment


def _uleb(value):
    data = bytearray()
    while True:
        byte = value & 0x7f
        value >>= 7
        data.append(byte | (0x80 if value else 0))
        if not value:
            return bytes(data)


def dynamic_fixture(*, class_count=8, target_indices=None, relative=False, subtype=0,
                    chained=False, encrypted=None, long_function=False, bad_uleb=False,
                    classlist_entries=None):
    """返回 (image bytes, metadata dict)，所有类拥有独立 class/RO/name。

    target_indices=None 表示最后一个类；空 tuple 表示缺失；重复目标使用不同类。
    classlist_entries 仅用于预算例：尾部列表项复用首个 class 指针。
    """
    if target_indices is None:
        target_indices = (class_count - 1,)
    targets = set(target_indices)
    count = class_count if classlist_entries is None else classlist_entries
    if not 0 < class_count <= count:
        raise ValueError('fixture class count')

    text_start = 0x1000
    lengths = (8200, 16, 16) if long_function else (16, 16, 16)
    functions = [text_start]
    for length in lengths:
        functions.append(functions[-1] + length)
    text_end = _align(functions[-1] + 16, 0x1000)
    classlist = text_end
    classdata = _align(classlist + count * 8)
    meta = classdata + class_count * 40
    ro_start = _align(meta + 40)
    meta_ro = ro_start + class_count * 72
    method_start = _align(meta_ro + 72)
    stride = 12 if relative else 24
    instance_list = method_start
    meta_list = _align(instance_list + 8 + 2 * stride, 8)
    const_end = _align(meta_list + 8 + stride)
    selrefs = const_end
    classnames = _align(selrefs + 24)
    names_size = class_count * 16
    selectors = _align(classnames + names_size)
    selector_offsets = []
    cursor = selectors
    for selector, _, _ in METHODS:
        selector_offsets.append(cursor)
        cursor += len(selector) + 1
    selector_end = cursor
    types = _align(cursor)
    type_offsets = []
    cursor = types
    for _, _, abi in METHODS:
        type_offsets.append(cursor)
        cursor += len(abi) + 1
    type_end = cursor
    data_end = _align(cursor, 0x1000)
    starts_off = data_end
    starts = b''.join(_uleb(v - (functions[i-1] if i else 0))
                      for i, v in enumerate(functions)) + b'\0'
    if bad_uleb:
        starts = b'\xff' * 10 + b'\x7f\0'
    file_size = _align(starts_off + len(starts) + 32, 0x1000)

    def section(name, segment, off, length, flags=0, alignment=3):
        return struct.pack('<16s16sQQIIIIIIII', name.encode(), segment.encode(),
                           BASE + off, length, off, alignment, 0, 0, flags, 0, 0, 0)

    def segment(name, start, end, sections=()):
        return struct.pack('<II16sQQQQiiII', 0x19, 72 + 80 * len(sections), name.encode(),
                           BASE + start, end - start, start, end - start, 7, 5,
                           len(sections), 0) + b''.join(sections)

    commands = [
        struct.pack('<II16s', 0x1b, 24, bytes.fromhex('102132435465768798a9bacbdcedfe0f')),
        segment('__TEXT', 0, text_end, (
            section('__text', '__TEXT', text_start, text_end - text_start, 0x80000400, 2),)),
        segment('__DATA', classlist, data_end, (
            section('__objc_classlist', '__DATA', classlist, count * 8),
            section('__objc_data', '__DATA', classdata, (class_count + 1) * 40),
            section('__objc_const', '__DATA', ro_start, const_end - ro_start),
            section('__objc_selrefs', '__DATA', selrefs, 24),
            section('__objc_classname', '__DATA', classnames, names_size, 2, 0),
            section('__objc_methname', '__DATA', selectors, selector_end - selectors, 2, 0),
            section('__objc_methtype', '__DATA', types, type_end - types, 2, 0))),
        segment('__LINKEDIT', data_end, file_size),
        struct.pack('<4I', 0x26, 16, starts_off, len(starts)),
    ]
    if chained:
        commands.append(struct.pack('<4I', 0x80000034, 16, starts_off + 16, 8))
    if encrypted:
        off, length = (classlist, 8) if encrypted is True else encrypted
        commands.append(struct.pack('<6I', 0x2c, 24, off, length, 1, 0))
    body = b''.join(commands)
    header = struct.pack('<8I', 0xfeedfacf, 0x100000c, subtype, 2,
                         len(commands), len(body), 0, 0) + body
    assert len(header) <= text_start
    image = bytearray(file_size)
    image[:len(header)] = header
    for i in range(class_count):
        cls, ro, name = classdata + i * 40, ro_start + i * 72, classnames + i * 16
        struct.pack_into('<Q', image, classlist + i * 8, BASE + cls)
        struct.pack_into('<5Q', image, cls, BASE + meta, 0, 0, 0, BASE + ro)
        struct.pack_into('<4I7Q', image, ro, 0, 0, 0, 0, 0, BASE + name,
                         BASE + instance_list if i in targets else 0, 0, 0, 0, 0)
        value = OWNER if i in targets else f'NoCache{i:05d}'
        encoded = value.encode() + b'\0'
        image[name:name + len(encoded)] = encoded
    for i in range(class_count, count):
        struct.pack_into('<Q', image, classlist + i * 8, BASE + classdata)
    struct.pack_into('<5Q', image, meta, BASE + meta, 0, 0, 0, BASE + meta_ro)
    target_name = classnames + (next(iter(targets)) if targets else 0) * 16
    struct.pack_into('<4I7Q', image, meta_ro, 1, 0, 0, 0, 0, BASE + target_name,
                     BASE + meta_list, 0, 0, 0, 0)
    flags = stride | (0x80000000 if relative else 0)
    struct.pack_into('<II', image, instance_list, flags, 2)
    struct.pack_into('<II', image, meta_list, flags, 1)
    expected = []
    for i, (selector, class_method, abi) in enumerate(METHODS):
        entry = meta_list + 8 if class_method else instance_list + 8 + (i-1) * stride
        image[selector_offsets[i]:selector_offsets[i] + len(selector) + 1] = selector.encode() + b'\0'
        image[type_offsets[i]:type_offsets[i] + len(abi) + 1] = abi.encode() + b'\0'
        struct.pack_into('<Q', image, selrefs + i * 8, BASE + selector_offsets[i])
        if relative:
            struct.pack_into('<iii', image, entry, selrefs + i * 8 - entry,
                             type_offsets[i] - (entry + 4), functions[i] - (entry + 8))
        else:
            struct.pack_into('<3Q', image, entry, BASE + selector_offsets[i],
                             BASE + type_offsets[i], BASE + functions[i])
        code = struct.pack('<I', 0xd65f03c0) * (lengths[i] // 4)
        image[functions[i]:functions[i] + lengths[i]] = code
        expected.append(dict(owner=OWNER, selector=selector, classMethod=class_method,
                             entryVM=BASE + entry, impVM=BASE + functions[i],
                             offset=functions[i], length=lengths[i], abi=abi, code=code))
    image[starts_off:starts_off + len(starts)] = starts
    # Fixture structural validity comes from the existing independent parser.
    parse_layout(header, file_size)
    return bytes(image), dict(header=header, classlist=classlist, classdata=classdata,
                             ro=ro_start, names=classnames, meta=meta, meta_ro=meta_ro,
                             method_start=method_start, functions=functions,
                             starts_offset=starts_off, expected=expected)


def decode_receipt(raw):
    if raw[:8] != MAGIC:
        raise ValueError('receiptMagic')
    records, cursor = [], 8
    while cursor < len(raw):
        if len(raw) - cursor < 13:
            raise ValueError('recordHeaderTruncated')
        kind, offset, length = struct.unpack_from('<BQI', raw, cursor)
        cursor += 13
        if length > len(raw) - cursor:
            raise ValueError('recordPayloadTruncated')
        payload = raw[cursor:cursor + length]
        cursor += length
        records.append((kind, offset, payload))
    return records


class DynamicNativeReaderTests(unittest.TestCase):
    executable_path = None
    build_directories = []

    def test_self_check_enters_main_without_image_or_output_paths(self):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp') as temporary:
            work = Path(temporary)
            run = subprocess.run([str(self.executable()), '--self-check'], cwd=work,
                                 capture_output=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertEqual(run.stdout, b'CK_PRIVATE_READER_SELF_CHECK_V1\n')
            self.assertEqual(run.stderr, b'')
            self.assertEqual(list(work.iterdir()), [])
            invalid = subprocess.run([str(self.executable()), '--self-check', 'extra'],
                                     cwd=work, capture_output=True, timeout=10)
            self.assertEqual(invalid.returncode, 2)
            self.assertEqual(list(work.iterdir()), [])

    @classmethod
    def executable(cls):
        if cls.executable_path:
            return cls.executable_path
        supplied = os.environ.get('CK_DYNAMIC_READER')
        if supplied:
            cls.executable_path = Path(supplied)
            return cls.executable_path
        source = ROOT / 'scripts/device_collection_sources/private-dynamic-reader.c'
        if not source.is_file():
            raise AssertionError('native dynamic reader source is not implemented')
        project_root = ROOT.parent.parent if ROOT.name == 'final-landing-candidate' else ROOT
        cache = project_root / 'tmp/dynamic-reader-tests'
        cache.mkdir(parents=True, exist_ok=True)
        # 缓存可共享；构建产物和日志必须属于本次编译，避免并行验证互相覆盖。
        directory = tempfile.TemporaryDirectory(prefix='build-', dir=cache)
        cls.build_directories.append(directory)
        build = Path(directory.name)
        zig = project_root / 'tmp/release-evidence-toolchain/zig-windows-x86_64-0.13.0/zig.exe'
        compiler = str(zig) if os.name == 'nt' and zig.is_file() else (
            shutil.which('cc') or shutil.which('clang') or shutil.which('zig'))
        if not compiler:
            raise AssertionError('C compiler unavailable; required native behavior not executed')
        compiler_command = [compiler] + (['cc'] if Path(compiler).stem == 'zig' else [])
        output = build / ('private-dynamic-reader.exe' if os.name == 'nt' else 'private-dynamic-reader')
        command = compiler_command + ['-std=c11', '-Wall', '-Wextra', '-Werror', '-O2',
                   '-DCK_DYNAMIC_READER_TESTING=1',
                   str(source), '-o', str(output)]
        env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(cache / 'global-cache'),
                   ZIG_LOCAL_CACHE_DIR=str(cache / 'local-cache'))
        result = _run_process(command, cwd=ROOT, env=env, timeout=60)
        (build / 'build.log').write_text(result.stdout + result.stderr, encoding='utf-8')
        if result.returncode:
            raise AssertionError(f'native build exit {result.returncode}:\n{result.stdout}{result.stderr}')
        cls.executable_path = output
        return output

    def run_native(self, image):
        executable = self.executable()
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-native-') as temporary:
            work = Path(temporary)
            source, receipt, progress = work / 'Main', work / 'receipt.bin', work / 'progress.json'
            source.write_bytes(image)
            start = time.monotonic()
            result = subprocess.run([str(executable), str(source), str(receipt), str(progress)],
                                    capture_output=True, timeout=60)
            elapsed = time.monotonic() - start
            self.assertTrue(receipt.is_file(), result.stderr.decode(errors='replace'))
            raw = receipt.read_bytes()
            self.last_progress = json.loads(progress.read_text(encoding='ascii'))
        records = decode_receipt(raw)
        self.assertTrue(records)
        self.assertEqual(records[0], (4, len(image), b''))
        self.assertEqual(sum(kind == 4 for kind, _, _ in records), 1)
        self.assertEqual(records[-1][0], 2)
        self.assertEqual(sum(kind == 2 for kind, _, _ in records), 1)
        reads = [(off, data) for kind, off, data in records if kind == 1]
        self.assertLessEqual(len(reads), 100000)
        self.assertLessEqual(sum(len(data) for _, data in reads), 8388608)
        for offset, data in reads:
            self.assertGreater(len(data), 0)
            self.assertEqual(data, image[offset:offset + len(data)])
        methods = []
        for kind, offset, data in records:
            self.assertIn(kind, (1, 2, 3, 4))
            if kind == 3:
                self.assertEqual(offset, 0)
                for line in data.decode('ascii').splitlines():
                    fields = line.split('|')
                    self.assertEqual(len(fields), 8)
                    methods.append(dict(owner=fields[0], selector=fields[1], classMethod=fields[2] == '1',
                                        entryVM=int(fields[3], 0), impVM=int(fields[4], 0),
                                        offset=int(fields[5], 0), length=int(fields[6], 0), abi=fields[7]))
        return result, records[-1][2].decode('ascii'), reads, methods, elapsed

    def assert_complete(self, image, metadata):
        result, state, reads, methods, elapsed = self.run_native(image)
        self.assertEqual(result.returncode, 0, (state, result.stderr))
        self.assertEqual(state, 'complete')
        self.assertEqual(self.last_progress['phase'], 'finished')
        self.assertEqual(self.last_progress['state'], 'complete')
        self.assertEqual(self.last_progress['reason'], 'complete')
        self.assertEqual(self.last_progress['schemaVersion'], 1)
        self.assertTrue(self.last_progress['complete'])
        self.assertGreaterEqual(self.last_progress['classesScanned'], 1)
        self.assertGreaterEqual(self.last_progress['methodsScanned'], 3)
        self.assertGreater(self.last_progress['bytesScanned'], 0)
        self.assertGreaterEqual(self.last_progress['elapsedMs'], 0)
        self.assertEqual(len(methods), 3)
        observed = {row['selector']: row for row in methods}
        for expected in metadata['expected']:
            self.assertEqual(observed[expected['selector']], {k: v for k, v in expected.items() if k != 'code'})
            self.assertTrue(any(off <= expected['offset'] and
                                off + len(data) >= expected['offset'] + expected['length'] and
                                data[expected['offset'] - off:expected['offset'] - off + expected['length']] == expected['code']
                                for off, data in reads))
        return reads, elapsed

    def test_27547_classes_target_last_reads_complete_current_methods(self):
        image, meta = dynamic_fixture(class_count=27547)
        reads, elapsed = self.assert_complete(image, meta)
        self.assertGreater(len(reads), 4096, 'real source reads must not be hidden inside old frame budget')
        self.assertLess(elapsed, 60, 'large class discovery must not launch a shell per pointer')

    def test_large_classlist_without_target_is_explicit(self):
        image, _ = dynamic_fixture(class_count=27547, target_indices=())
        result, state, _, methods, _ = self.run_native(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state, 'class-not-found')
        self.assertEqual(self.last_progress['phase'], 'finished')
        self.assertEqual(self.last_progress['state'], 'partial')
        self.assertEqual(self.last_progress['reason'], 'class-not-found')
        self.assertEqual(self.last_progress['classesScanned'], 27547)
        self.assertFalse(self.last_progress['complete'])
        self.assertEqual(methods, [])

    def test_external_kill_leaves_early_progress_without_receipt(self):
        executable = self.executable()
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-killed-') as temporary:
            work = Path(temporary)
            image, _ = dynamic_fixture()
            source, receipt, progress = work / 'Main', work / 'receipt.bin', work / 'progress.json'
            source.write_bytes(image)
            child = subprocess.Popen([str(executable), str(source), str(receipt), str(progress)],
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                     env=dict(os.environ, CK_DYNAMIC_READER_TEST_PAUSE_AFTER_START_MS='5000'))
            def stop_child():
                if child.poll() is None:
                    child.kill()
                child.wait(timeout=5)
            self.addCleanup(stop_child)
            deadline = time.monotonic() + 5
            started = None
            while time.monotonic() < deadline and child.poll() is None:
                if progress.is_file():
                    try:
                        started = json.loads(progress.read_text(encoding='ascii'))
                    except (OSError, json.JSONDecodeError):
                        time.sleep(.005)
                        continue
                    if started.get('phase') == 'starting' and started.get('state') == 'running':
                        break
                time.sleep(.005)
            self.assertIsNotNone(started, 'reader must atomically write startup progress before image/receipt IO')
            self.assertEqual(started['phase'], 'starting')
            self.assertEqual(started['schemaVersion'], 1)
            self.assertEqual(started['state'], 'running')
            self.assertFalse(started['complete'])
            self.assertFalse(receipt.exists(), 'receipt is deliberately opened after the startup checkpoint')
            child.kill()
            killed_status = child.wait(timeout=5)
            self.assertNotEqual(killed_status, 0)
            latest = json.loads(progress.read_text(encoding='ascii'))
            self.assertEqual(latest, started)
            self.assertEqual(latest['state'], 'running')
            self.assertFalse(receipt.exists())

    def test_image_open_failure_is_recorded_as_error(self):
        executable = self.executable()
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-open-failed-') as temporary:
            work = Path(temporary)
            receipt, progress = work / 'receipt.bin', work / 'progress.json'
            result = subprocess.run([str(executable), str(work / 'missing-image'),
                                     str(receipt), str(progress)], capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 2, result.stderr.decode(errors='replace'))
            state = json.loads(progress.read_text(encoding='ascii'))
            self.assertEqual(state['schemaVersion'], 1)
            self.assertEqual(state['state'], 'error')
            self.assertEqual(state['reason'], 'image-open-failed')
            self.assertEqual(state['phase'], 'image-open')
            self.assertFalse(state['complete'])
            self.assertFalse(receipt.exists())

    def test_progress_replace_failure_retains_first_system_error(self):
        executable = self.executable()
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-progress-error-') as temporary:
            work = Path(temporary)
            progress = work / 'progress.json'
            progress.mkdir()
            marker = progress / 'existing'
            marker.write_text('preserve', encoding='ascii')
            result = subprocess.run([str(executable), str(work / 'missing-image'),
                                     str(work / 'receipt.bin'), str(progress)],
                                    capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 2)
            error = result.stderr.decode('ascii')
            self.assertRegex(error, r'progress-io-error operation=replace errno=\d+ systemCode=\d+ phase=starting')
            self.assertEqual(error.count('progress-io-error'), 1)
            self.assertEqual(marker.read_text(encoding='ascii'), 'preserve')
            self.assertFalse((work / 'receipt.bin').exists())
            self.assertEqual(list(work.glob('progress.json.tmp.*')), [])

    if os.name == 'nt':
        def test_windows_progress_replace_waits_for_short_read_handle(self):
            self.check_windows_progress_lock(released=True)

        def test_windows_progress_replace_retains_snapshot_on_persistent_lock(self):
            self.check_windows_progress_lock(released=False)

        def check_windows_progress_lock(self, *, released):
            import ctypes
            from ctypes import wintypes
            executable = self.executable()
            with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-progress-lock-') as temporary:
                work = Path(temporary)
                source, receipt, progress = work / 'Main', work / 'receipt.bin', work / 'progress.json'
                source.write_bytes(dynamic_fixture()[0])
                kernel = ctypes.WinDLL('kernel32', use_last_error=True)
                kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                                              wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
                kernel.CreateFileW.restype = wintypes.HANDLE
                kernel.CloseHandle.argtypes = [wintypes.HANDLE]
                snapshot = '{"existing":"snapshot"}\n'
                progress.write_text(snapshot, encoding='ascii')
                handle = kernel.CreateFileW(str(progress), 0x80000000, 1, None, 3, 0, None)
                self.assertNotEqual(handle, wintypes.HANDLE(-1).value)
                def close_handle():
                    nonlocal handle
                    if handle is not None:
                        kernel.CloseHandle(handle)
                        handle = None
                self.addCleanup(close_handle)
                child = subprocess.Popen([str(executable), str(source), str(receipt), str(progress)],
                                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                def stop_child():
                    if child.poll() is None:
                        child.kill()
                    child.communicate(timeout=5)
                self.addCleanup(stop_child)
                started = time.monotonic()
                observed = []
                try:
                    if released:
                        # 先持有旧快照的锁，再等真实临时快照写出；释放不依赖进程启动耗时。
                        temporary_progress = work / f'progress.json.tmp.{child.pid}'
                        deadline = time.monotonic() + 5
                        while not temporary_progress.is_file() and child.poll() is None and time.monotonic() < deadline:
                            time.sleep(.001)
                        self.assertTrue(temporary_progress.is_file(), 'reader must attempt a real snapshot')
                        time.sleep(.02)
                        observed.append(progress.read_text(encoding='ascii'))
                        close_handle()
                    _, stderr = child.communicate(timeout=10)
                finally:
                    if handle is not None:
                        observed.append(progress.read_text(encoding='ascii'))
                        close_handle()
                self.assertEqual(observed, [snapshot])
                if released:
                    self.assertEqual(child.returncode, 0, stderr.decode(errors='replace'))
                    self.assertTrue(json.loads(progress.read_text(encoding='ascii'))['complete'])
                else:
                    self.assertEqual(child.returncode, 2)
                    self.assertIn('operation=replace errno=0 systemCode=5 phase=starting', stderr.decode('ascii'))
                    self.assertEqual(stderr.decode('ascii').count('progress-io-error'), 1)
                    self.assertLess(time.monotonic() - started, 3)
                    self.assertEqual(progress.read_text(encoding='ascii'), snapshot)
                    self.assertFalse(receipt.exists())

    def test_layout_failure_has_matching_partial_terminal_state(self):
        executable = self.executable()
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='dynamic-layout-failed-') as temporary:
            work = Path(temporary)
            source, receipt, progress = work / 'Main', work / 'receipt.bin', work / 'progress.json'
            source.write_bytes(b'not a Mach-O image'.ljust(32, b'\0'))
            result = subprocess.run([str(executable), str(source), str(receipt), str(progress)],
                                    capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 1, result.stderr.decode(errors='replace'))
            state = json.loads(progress.read_text(encoding='ascii'))
            self.assertEqual(state['state'], 'partial')
            self.assertEqual(state['phase'], 'finished')
            self.assertEqual(state['reason'], 'unsupported-mach-o')
            self.assertFalse(state['complete'])
            self.assertTrue(receipt.is_file())

    def test_duplicate_target_cannot_choose_first_owner(self):
        image, _ = dynamic_fixture(target_indices=(2, 7))
        result, state, _, methods, _ = self.run_native(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state, 'class-ambiguous')
        self.assertEqual(methods, [])

    def test_relative_indirect_entries_and_class_method_resolve(self):
        self.assert_complete(*dynamic_fixture(relative=True))

    def test_read_count_budget_preserves_partial_receipt(self):
        image, _ = dynamic_fixture(class_count=40000)
        result, state, reads, methods, _ = self.run_native(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state, 'read-count-budget')
        self.assertEqual(len(reads), 100000)
        self.assertEqual(methods, [])

    def test_actual_read_byte_budget_includes_repeated_metadata_reads(self):
        image, _ = dynamic_fixture(class_count=1, target_indices=(), classlist_entries=700000)
        result, state, reads, methods, _ = self.run_native(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state, 'read-byte-budget')
        self.assertGreater(sum(len(data) for _, data in reads), 8 * 1024 * 1024 - 256)
        self.assertEqual(methods, [])

    def test_chained_fixups_and_arm64e_are_explicitly_unsupported(self):
        for options, expected in ((dict(chained=True), 'chained-fixups-unsupported'),
                                  (dict(subtype=2), 'arm64e-unsupported')):
            with self.subTest(options=options):
                result, state, _, methods, _ = self.run_native(dynamic_fixture(**options)[0])
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(state, expected)
                self.assertEqual(methods, [])

    def test_encrypted_ranges_are_never_read_or_interpreted(self):
        image, meta = dynamic_fixture(encrypted=True)
        result, state, reads, methods, _ = self.run_native(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state, 'encrypted-range')
        self.assertFalse(any(off < meta['classlist'] + 8 and meta['classlist'] < off + len(data)
                             for off, data in reads))
        self.assertEqual(methods, [])

    def test_class_pointer_outside_declared_data_fails(self):
        image, meta = dynamic_fixture()
        bad = bytearray(image)
        struct.pack_into('<Q', bad, meta['classlist'], BASE + 0x1000)
        result, state, _, methods, _ = self.run_native(bytes(bad))
        self.assertNotEqual(result.returncode, 0)
        self.assertNotEqual(state, 'complete')
        self.assertEqual(methods, [])

    def test_overflowing_function_uleb_is_not_a_code_boundary(self):
        result, state, _, methods, _ = self.run_native(dynamic_fixture(bad_uleb=True)[0])
        self.assertNotEqual(result.returncode, 0)
        self.assertNotEqual(state, 'complete')
        self.assertEqual(methods, [])

    def test_function_over_8192_is_not_read_as_truncated_complete_body(self):
        image, meta = dynamic_fixture(long_function=True)
        result, state, reads, methods, _ = self.run_native(image)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotEqual(state, 'complete')
        self.assertFalse(any(row['selector'] == 'sharedImageCache' for row in methods))
        self.assertFalse(any(off <= meta['functions'][0] < off + len(data) for off, data in reads))

    def test_truncated_header_is_rejected_with_nonzero_exit(self):
        result, state, _, methods, _ = self.run_native(b'\xcf\xfa\xed\xfe' + b'\0' * 12)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotEqual(state, 'complete')
        self.assertEqual(methods, [])

    def test_legacy_encryption_command_cannot_bypass_read_guard(self):
        image, meta = dynamic_fixture(encrypted=True)
        bad = bytearray(image)
        position = 32
        for _ in range(struct.unpack_from('<I', bad, 16)[0]):
            command, size = struct.unpack_from('<II', bad, position)
            if command == 0x2c:
                struct.pack_into('<I', bad, position, 0x21)
                break
            position += size
        result, state, reads, methods, _ = self.run_native(bytes(bad))
        self.assertNotEqual(result.returncode, 0)
        self.assertNotEqual(state, 'complete')
        self.assertFalse(any(off < meta['classlist'] + 8 and meta['classlist'] < off + len(data)
                             for off, data in reads))
        self.assertEqual(methods, [])

    def test_invalid_names_zero_uuid_and_overlapping_sections_stop_before_classes(self):
        image, meta = dynamic_fixture()
        segments = []
        position = 32
        for _ in range(struct.unpack_from('<I', image, 16)[0]):
            command, size = struct.unpack_from('<II', image, position)
            if command == 0x19:
                segments.append(position)
            position += size
        bad_name = bytearray(image)
        bad_name[segments[0] + 8 + 8] = ord('x')  # __TEXT\0\0x is not a fixed C name.
        zero_uuid = bytearray(image)
        zero_uuid[40:56] = b'\0' * 16
        overlap = bytearray(image)
        # Extend classlist into the adjacent class-data section while staying within segment.
        data_segment = segments[1]
        struct.pack_into('<Q', overlap, data_segment + 72 + 40,
                         meta['classdata'] - meta['classlist'] + 8)
        for case, bad in (('fixed-name', bad_name), ('zero-uuid', zero_uuid), ('overlap', overlap)):
            with self.subTest(case=case):
                result, state, reads, methods, _ = self.run_native(bytes(bad))
                self.assertNotEqual(result.returncode, 0)
                self.assertNotEqual(state, 'complete')
                self.assertFalse(any(off >= meta['classlist'] for off, _ in reads))
                self.assertEqual(methods, [])

    def test_target_name_at_section_end_requires_real_nul_byte(self):
        image, meta = dynamic_fixture(class_count=1)
        bad = bytearray(image)
        position = 32
        for _ in range(struct.unpack_from('<I', image, 16)[0]):
            command, size = struct.unpack_from('<II', image, position)
            if command == 0x19:
                for index in range(struct.unpack_from('<I', image, position + 64)[0]):
                    section = position + 72 + index * 80
                    if image[section:section + 16].rstrip(b'\0') == b'__objc_classname':
                        struct.pack_into('<Q', bad, section + 40, len(OWNER))
            position += size
        result, state, _, methods, _ = self.run_native(bytes(bad))
        self.assertNotEqual(result.returncode, 0)
        self.assertNotEqual(state, 'complete')
        self.assertEqual(methods, [])


if __name__ == '__main__':
    unittest.main()
