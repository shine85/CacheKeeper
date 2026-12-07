"""显式 Zig + rcodesign 构建自有读取器；不安装依赖或操作手机。新文件，无旧版本。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import time

from private_dynamic_profiles import generate_header_text
from private_reader_signature import PERMISSIONS, inspect_reader_signature

ROOT = Path(__file__).resolve().parents[1]


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def signing_command(signer, entitlements, source, output):
    # rcodesign 的 scoped 参数以冒号切分；Windows 盘符必须显式指定 main 作用域。
    return [str(signer), 'sign', '--digest', 'sha256', '--binary-identifier',
            'dev.local.cachekeeper.private-reader', '--entitlements-xml-file',
            'main:' + str(entitlements), '--timestamp-url', 'none', str(source), str(output)]


def _code_sections(raw):
    result = {}
    offset = 32
    for _ in range(struct.unpack_from('<I', raw, 16)[0]):
        command, length = struct.unpack_from('<II', raw, offset)
        if command == 0x19:
            for index in range(struct.unpack_from('<I', raw, offset + 64)[0]):
                entry = offset + 72 + index * 80
                section, segment = struct.unpack_from('<16s16s', raw, entry)
                flags = struct.unpack_from('<I', raw, entry + 64)[0]
                if flags & 0x80000400:
                    size = struct.unpack_from('<Q', raw, entry + 40)[0]
                    start = struct.unpack_from('<I', raw, entry + 48)[0]
                    if start + size > len(raw):
                        raise ValueError('codeSectionBounds')
                    key = segment.rstrip(b'\0').decode() + '/' + section.rstrip(b'\0').decode()
                    if key in result:
                        raise ValueError('duplicateCodeSection')
                    result[key] = dict(offset=start, bytes=size,
                                       sha256=hashlib.sha256(raw[start:start + size]).hexdigest())
        offset += length
    if not result:
        raise ValueError('noCodeSections')
    return result


def build(zig, sdk, signer, output):
    paths = [ROOT / 'scripts/device_collection_sources/private-dynamic-reader.c',
             ROOT / 'scripts/device_collection_sources/private-dynamic-targets.h',
             ROOT / 'scripts/private_dynamic_profiles.py']
    if paths[1].read_bytes() != generate_header_text().encode('utf-8'):
        raise ValueError('targetHeaderCatalogMismatch')
    before = {str(path.relative_to(ROOT)): sha256(path) for path in paths}
    output.mkdir(parents=True, exist_ok=False)
    report = dict(schemaVersion=1, steps=[], sourcesSHA256=before, deviceExecuted=False,
                  rootHideExecutionVerified=False, result='failed')
    environment = os.environ.copy()
    environment.update(ZIG_GLOBAL_CACHE_DIR=str(output / 'global-cache'),
                       ZIG_LOCAL_CACHE_DIR=str(output / 'local-cache'))

    def run(name, command):
        started = time.monotonic()
        try:
            result = subprocess.run([str(part) for part in command], capture_output=True,
                                    text=True, encoding='utf-8', errors='replace',
                                    timeout=60, cwd=ROOT, env=environment)
        except subprocess.TimeoutExpired as error:
            report['steps'].append(dict(name=name, command=list(map(str, command)),
                                         exitCode=None, timedOut=True))
            raise RuntimeError(name + ':timeout') from error
        row = dict(name=name, command=list(map(str, command)), exitCode=result.returncode,
                   stdout=result.stdout, stderr=result.stderr,
                   elapsedSeconds=time.monotonic() - started)
        report['steps'].append(row)
        if result.returncode:
            raise RuntimeError(name + ':exit:' + str(result.returncode))
        return result.stdout.strip()

    try:
        version = run('signer-version', [signer, '--version'])
        if version != 'apple-codesign 0.29.0':
            raise ValueError('reviewedSignerVersionRequired:0.29.0')
        settings = sdk / 'SDKSettings.plist'
        sdk_version = plistlib.loads(settings.read_bytes()).get('Version')
        report.update(signerSHA256=sha256(signer), signerVersion=version,
                      zigSHA256=sha256(zig), sdkDirectoryVersion='16.5',
                      sdkMetadataVersion=sdk_version, sdkSettingsSHA256=sha256(settings))
        # theos/sdks 固定 16.5 目录原件内的 SDKSettings 仍写 16.4，绑定原件而非伪造版本。
        if (sdk.name != 'iPhoneOS16.5.sdk' or sdk_version != '16.4' or
                sha256(settings) != 'e402d200c37290c9bb7c92d8f4b2dbb00374fa9b73bddd16f613fafa92f625a4'):
            raise ValueError('reviewedTheosSDKSettingsRequired')
        aliases = output / 'link-aliases'
        aliases.mkdir()
        shutil.copyfile(sdk / 'usr/lib/libSystem.B.tbd', aliases / 'libSystem.tbd')
        report['libSystemStubSHA256'] = sha256(aliases / 'libSystem.tbd')
        entitlements = output / 'entitlements.plist'
        entitlements.write_bytes(plistlib.dumps(PERMISSIONS, sort_keys=True))
        linked, signed = output / 'reader-linked.ios', output / 'ck-private-reader'
        run('compile', [zig, 'build-exe', '-target', 'aarch64-ios.16.0', '--sysroot', sdk,
                        '-isystem', sdk / 'usr/include', '-L', aliases, '-L', sdk / 'usr/lib',
                        '-lc', '--entitlements', entitlements, '-O', 'ReleaseFast',
                        '-femit-bin=' + str(linked), '-cflags', '-Wall', '-Wextra', '-Werror',
                        '--', paths[0]])
        run('sign', signing_command(signer, entitlements, linked, signed))
        report['signature'] = inspect_reader_signature(signed.read_bytes())
        original_sections = _code_sections(linked.read_bytes())
        if original_sections != _code_sections(signed.read_bytes()):
            raise ValueError('signedCodeSectionsChanged')
        report['unchangedCodeSections'] = original_sections
        if before != {str(path.relative_to(ROOT)): sha256(path) for path in paths}:
            raise ValueError('sourceChangedDuringBuild')
        report.update(result='passed', linkedSHA256=sha256(linked), artifactSHA256=sha256(signed),
                      artifactBytes=signed.stat().st_size)
        return report
    finally:
        (output / 'build.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n',
                                          encoding='utf-8', newline='\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('zig', 'sdk', 'signer', 'output'):
        parser.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    result = build(args.zig.resolve(), args.sdk.resolve(), args.signer.resolve(), args.output.resolve())
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
