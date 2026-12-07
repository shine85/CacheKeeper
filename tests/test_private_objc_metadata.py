"""动态方法元数据的真实 Bash 回归。"""
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'tests'))

import private_contract_candidate as candidate
from test_technical_macho import BASE, objc_fixture


class PrivateObjCMetadataTests(unittest.TestCase):
    def run_shell(self, fixture, *, cwd=None):
        bash = shutil.which('bash')
        self.assertIsNotNone(bash, '元数据回归需要真实 Bash')
        sources = ROOT / 'scripts' / 'device_collection_sources'
        script = '\n'.join((sources / name).read_text(encoding='utf-8') for name in
                           ('private-contract-template.sh', 'objc-dependencies.sh'))
        # 通过 stdin 提供脚本，避免 Windows 命令行长度限制改变测试输入。
        return subprocess.run([bash, '--noprofile', '--norc', '-s'],
                              input=script + '\n' + fixture, capture_output=True,
                              text=True, encoding='utf-8', timeout=30, cwd=cwd)

    def bounded_reader(self, image, commands, *, preamble=''):
        with tempfile.TemporaryDirectory(dir=ROOT / 'tmp', prefix='private-string-') as tmp:
            work = Path(tmp)
            (work / 'Fixture').write_bytes(image)
            fixture = ('export PATH="/usr/bin:$PATH"\n'
                       f'CK_BINARY=Fixture CK_SIZE={len(image)} CK_MODE=pinned\n'
                       'CK_ACTIVE=fixture\n' + preamble + '\n' + commands + '\n'
                       'printf "READ|%s\\n" "$CK_READ"\nCK_ACTIVE=""\n')
            return self.run_shell(fixture, cwd=work)

    @staticmethod
    def backpressured_od():
        # 数值字节不变；合法空白超过管道容量，稳定暴露提前关闭读端。
        return r'''
od() {
    command od "$@" | {
        IFS= read -r first
        printf '%s\n' "$first"
        printf '%262144s\n' ''
        cat
    }
}
'''

    def test_bounded_cstring_drains_producer_before_emitting_exact_prefix(self):
        image = b'normal\0' + b'UNREQUESTED_TRAILER'.ljust(249, b'X')
        result = self.bounded_reader(image, 'ck_cstring selector.string 0 256',
                                     preamble=self.backpressured_od())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        rows = [candidate._range(line.split('|')) for line in result.stdout.splitlines()
                if line.startswith('RANGE|')]
        self.assertEqual([(row['label'], row['data']) for row in rows],
                         [('selector.string', b'normal\0')])
        self.assertIn('READ|256\n', result.stdout)

    def test_class_name_drains_producer_and_keeps_only_terminated_name(self):
        _, image = objc_fixture()
        result = self.bounded_reader(image, f'''
ck_segment {BASE} {len(image)} 0 {len(image)}
ck_objc_ro_region {BASE + 0x1100} 1024
ck_objc_classref owner 4224
printf 'OWNER|%s\n' "$CK_OBJC_OBS_OWNER"
''', preamble=self.backpressured_od())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        rows = [candidate._range(line.split('|')) for line in result.stdout.splitlines()
                if line.startswith('RANGE|')]
        self.assertEqual(next(row['data'] for row in rows if row['label'] == 'owner.name'),
                         b'NewImageCache\0')
        self.assertIn('OWNER|NewImageCache\n', result.stdout)
        self.assertIn('READ|248\n', result.stdout)

    def test_bounded_cstring_preserves_nul_edges_and_unterminated_gap(self):
        for image, expected in ((b'\0' + b'X' * 255, b'\0'),
                                (b'A' * 255 + b'\0', b'A' * 255 + b'\0'),
                                (b'A' * 256, None)):
            with self.subTest(expected_length=None if expected is None else len(expected)):
                result = self.bounded_reader(image, 'ck_cstring selector.string 0 256')
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                rows = [candidate._range(line.split('|')) for line in result.stdout.splitlines()
                        if line.startswith('RANGE|')]
                self.assertEqual([row['data'] for row in rows], [] if expected is None else [expected])
                if expected is None:
                    self.assertIn('GAP|selector.string|unterminated-string\n', result.stdout)
                self.assertIn('READ|256\n', result.stdout)

    def test_bounded_string_pipeline_error_is_not_ignored(self):
        result = self.bounded_reader(b'normal\0' + b'X' * 249,
                                     'ck_cstring selector.string 0 256', preamble=r'''
od() { command od "$@"; return 37; }
''')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('GAP|reader|string-decode-failed\n', result.stdout)
        self.assertNotIn('RANGE|', result.stdout)
        self.assertIn('APP_END|fixture|failed\n', result.stdout)

    def test_string_crosses_retained_gap_without_repeating_bytes(self):
        result = self.run_shell(r'''
CK_SIZE=1024 CK_OBJC_LABEL=follow CK_OBJC_META_NUMBER=0
ck_map() { CK_MAP=$1; CK_AVAILABLE=$((1024-$1)); }
ck_read() {
    case "$1:$2" in
        100:2) CK_B64=YWI=;;
        104:3) CK_B64=ZWYA;;
        *) printf 'UNEXPECTED_READ|%s|%s\n' "$1" "$2"; exit 1;;
    esac
    CK_SHA=$(printf '%s' "$CK_B64" | base64 -d | sha256sum)
    CK_SHA=${CK_SHA%% *}
}
CK_B64=Y2Q=; ck_objc_cache retained 102 2
ck_objc_string_fetch 100 7
printf 'VALUE|%s\n' "$CK_OBJC_STRING"
''')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        rows = [candidate._range(line.split('|')) for line in result.stdout.splitlines()
                if line.startswith('RANGE|')]
        self.assertEqual([(r['label'], r['offset'], r['length'], r['data']) for r in rows],
                         [('follow.meta0', 100, 2, b'ab'),
                          ('follow.meta1', 104, 3, b'ef\0')])
        self.assertIn('VALUE|abcdef\n', result.stdout)

    def test_consumer_accepts_complete_missing_gap_but_rejects_short_fragment(self):
        target = {'followMethods': [{'label': 'follow', 'dynamicOwner': 'Observed'}]}
        layout = {'file_size': 1024, 'encrypted': []}
        missing = {'state': 'missing', 'reason': 'objcMethodTypes',
                   'offset': 100, 'length': 2}
        for data, expected in ((b'ab', True), (b'a', False), (b'a\0', True),
                               (b'\0b', False), (b'abc', False)):
            with self.subTest(data=data), patch.object(candidate, 'dynamic_method',
                                                      return_value=missing):
                row = {'label': 'follow.meta0', 'offset': 100,
                       'length': len(data), 'data': data}
                self.assertEqual(candidate._expected_range(target, layout, row, {}, {}),
                                 expected)

    def test_string_metadata_limit_stops_before_reading(self):
        result = self.run_shell(r'''
CK_SIZE=1024 CK_OBJC_LABEL=follow CK_OBJC_META_NUMBER=4096
ck_map() { CK_MAP=$1; CK_AVAILABLE=$((1024-$1)); }
ck_read() { printf 'FORBIDDEN_READ\n'; CK_B64=QQA=; CK_SHA=unused; }
ck_objc_string_fetch 100 2
''')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('GAP|follow|metadata-count\n', result.stdout)
        self.assertNotIn('FORBIDDEN_READ', result.stdout)
        self.assertNotIn('RANGE|', result.stdout)

    def test_total_range_limit_retains_last_allowed_range_and_stops_next(self):
        result = self.run_shell(r'''
CK_RANGE_COUNT=4095
CK_B64=QQA=
CK_SHA=$(printf '%s' "$CK_B64" | base64 -d | sha256sum)
CK_SHA=${CK_SHA%% *}
ck_emit_range finalAllowed 100 2
printf 'COUNT|%s\n' "$CK_RANGE_COUNT"
ck_emit_range forbiddenExtra 102 2
printf 'FORBIDDEN_CONTINUATION\n'
''')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        rows = [candidate._range(line.split('|')) for line in result.stdout.splitlines()
                if line.startswith('RANGE|')]
        self.assertEqual([(row['label'], row['data']) for row in rows],
                         [('finalAllowed', b'A\0')])
        self.assertIn('COUNT|4096\n', result.stdout)
        self.assertTrue(result.stdout.endswith('GAP|reader|range-count\n'), result.stdout)
        self.assertNotIn('FORBIDDEN_CONTINUATION', result.stdout)

    def method_fixture(self, count, relative):
        _, image = objc_fixture()
        stride = 12 if relative else 24
        entries = []
        for index in range(count):
            matched = index == count - 1
            if relative:
                entry = BASE + 0x1308 + index * stride
                slot = BASE + (0x1098 if matched else 0x1090)
                entries.append(struct.pack('<iii', slot - entry,
                                           BASE + 0x680 - (entry + 4),
                                           BASE + 0x800 - (entry + 8)))
            else:
                entries.append(struct.pack('<QQQ', BASE + (0x620 if matched else 0x700),
                                           BASE + 0x680, BASE + 0x800))

        def words(raw):
            return ' '.join(map(str, raw))

        header = struct.pack('<II', 0x8000000c if relative else 24, count)
        return f'''
CK_IN_TABLE=0 CK_MAX_HEADER=0 CK_TOTAL_HEADER=0 CK_FIELD_CALLS=0
CK_CODE_VM={BASE + 0x800} CK_CODE_SIZE=256
ck_objc_fetch() {{ CK_HEADER=({words(image[0x1080:0x1088])}); }}
ck_objc_fetch_vm() {{
    case "$1:$2" in
        {BASE + 0x1100}:40) CK_HEADER=({words(image[0x1100:0x1128])});;
        {BASE + 0x1200}:72) CK_HEADER=({words(image[0x1200:0x1248])});;
        {BASE + 0x1300}:8) CK_HEADER=({words(header)});;
        {BASE + 0x1308}:{count * stride})
            CK_HEADER=({words(b''.join(entries))}); CK_IN_TABLE=1;;
        {BASE + 0x1090}:8) CK_HEADER=({words(struct.pack('<Q', BASE + 0x700))});;
        {BASE + 0x1098}:8) CK_HEADER=({words(struct.pack('<Q', BASE + 0x620))});;
        *) printf 'UNEXPECTED_FETCH|%s|%s\\n' "$1" "$2"; exit 1;;
    esac
}}
ck_objc_string_fetch() {{
    case "$1" in
        {BASE + 0x600}) CK_OBJC_STRING=NewImageCache;;
        {BASE + 0x620}) CK_OBJC_STRING=storeData:forKey:;;
        {BASE + 0x680}) CK_OBJC_STRING='v32@0:8@16@24';;
        *) printf 'UNEXPECTED_STRING|%s\\n' "$1"; exit 1;;
    esac
}}
# 仅记录生产解码器收到的工作集；字段计算仍由原函数执行。
eval "$(declare -f ck_u32 | sed '1s/ck_u32/ck_original_u32/')"
ck_u32() {{
    if ((CK_IN_TABLE)); then
        CK_FIELD_CALLS=$((CK_FIELD_CALLS+1))
        CK_TOTAL_HEADER=$((CK_TOTAL_HEADER+${{#CK_HEADER[@]}}))
        ((CK_MAX_HEADER>=${{#CK_HEADER[@]}})) || CK_MAX_HEADER=${{#CK_HEADER[@]}}
    fi
    ck_original_u32 "$1"
}}
ck_objc_follow follow 4224 NewImageCache {BASE + 0x620} storeData:forKey: 0
printf 'WORKSET|%s|%s|%s\\n' "$CK_MAX_HEADER" "$CK_TOTAL_HEADER" "$CK_FIELD_CALLS"
printf 'REQUESTS|%s\\n' "$CK_OBJC_REQUESTS"
'''

    def test_method_decoder_workset_stays_bounded_and_resolves_final_imp(self):
        # 方法数增加时，单次解码工作集仍只含当前方法或 selref。
        for relative in (False, True):
            for count in (64, 256):
                with self.subTest(relative=relative, count=count):
                    result = self.run_shell(self.method_fixture(count, relative))
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    workset = next(line for line in result.stdout.splitlines()
                                   if line.startswith('WORKSET|'))
                    actual = tuple(map(int, workset.split('|')[1:]))
                    expected = (12, count * (3 * 12 + 2 * 8), count * 5) if relative else (
                        24, count * 6 * 24, count * 6)
                    self.assertEqual(actual, expected)
                    self.assertIn(f'REQUESTS| follow:{BASE + 0x800}\n', result.stdout)


if __name__ == '__main__':
    unittest.main()
