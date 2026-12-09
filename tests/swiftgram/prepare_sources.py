"""Build unchanged fixed Postbox sources and their real dependency closure."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import re

SOURCE_REPOSITORY = 'https://github.com/Swiftgram/Telegram-iOS.git'
SOURCE_REVISION = 'ba54d9823d413f9816e5eee2724da77d5079f4cf'
TARGET = 'MediaBoxContractTests'
SCHEME = 'SwiftgramMediaBoxHarness'
SWIFT_MODULES = {
    'SwiftSignalKit': (('submodules/SSignalKit/SwiftSignalKit/Source', 'Swiftgram/SGSwiftSignalKit/Sources'), ()),
    'ManagedFile': (('submodules/ManagedFile/Sources',), ('SwiftSignalKit',)),
    'RangeSet': (('submodules/Utils/RangeSet/Sources',), ()),
    'Postbox': (('submodules/Postbox/Sources', 'Swiftgram/SGPostboxLocalPeerSearch/Sources'),
                ('SwiftSignalKit', 'ManagedFile', 'RangeSet', 'Crc32', 'sqlcipher', 'MurMurHash32',
                 'StringTransliteration', 'CryptoUtils', 'DarwinDirStat')),
}
C_MODULES = {
    'Crc32': 'submodules/Crc32', 'sqlcipher': 'submodules/sqlcipher',
    'MurMurHash32': 'submodules/MurMurHash32', 'StringTransliteration': 'submodules/StringTransliteration',
    'CryptoUtils': 'submodules/CryptoUtils', 'DarwinDirStat': 'submodules/Utils/DarwinDirStat',
}
SOURCE_ROOTS = tuple(dict.fromkeys(
    [Path(path).parent.as_posix() for paths, _ in SWIFT_MODULES.values() for path in paths]
    + list(C_MODULES.values())))
KEY_SHA256 = {
    'submodules/Postbox/Sources/MediaBox.swift': '67fec306a9828dca4015bc20ee9bfa26eeb0b19efa5506fa34df5924ec24e27b',
    'submodules/Postbox/Sources/StorageBox/StorageBox.swift': 'e8decd6aec655b368724d228ee94aee4c15bb161c56abcfbc6ef51718d3baced',
    'submodules/Postbox/Sources/Postbox.swift': '7d2ee3343775faee644bd2603596f159f97760afaa3d86b23d7a873a6b272c97',
}

def git(checkout, *args):
    return subprocess.run(['git', '-C', str(checkout), *args], check=True, capture_output=True,
                          text=True, timeout=60).stdout

def verify_sources(checkout, manifest_path):
    checkout = Path(checkout).resolve()
    if git(checkout, 'rev-parse', 'HEAD').strip() != SOURCE_REVISION:
        raise ValueError('upstream checkout is not the fixed source revision')
    if git(checkout, 'status', '--porcelain=v1', '--untracked-files=all').strip():
        raise ValueError('upstream checkout has modified or untracked files')
    entries = []
    for line in git(checkout, 'ls-tree', '-r', SOURCE_REVISION, '--', *SOURCE_ROOTS).splitlines():
        metadata, relative = line.split(chr(9), 1)
        mode, kind, blob = metadata.split()
        path = checkout / relative
        if mode not in ('100644', '100755') or kind != 'blob' or path.is_symlink() or not path.is_file():
            raise ValueError('missing or unsupported upstream input: ' + relative)
        raw = path.read_bytes()
        actual = hashlib.sha1(b'blob ' + str(len(raw)).encode() + bytes([0]) + raw).hexdigest()
        digest = hashlib.sha256(raw).hexdigest()
        if actual != blob or (relative in KEY_SHA256 and digest != KEY_SHA256[relative]):
            raise ValueError('pinned source bytes differ: ' + relative)
        entries.append(dict(path=relative, gitBlob=blob, sha256=digest, bytes=len(raw)))
    for root in SOURCE_ROOTS:
        if not any(row['path'].startswith(root + '/') for row in entries):
            raise ValueError('empty upstream module: ' + root)
    result = dict(schemaVersion=1, repository=SOURCE_REPOSITORY, revision=SOURCE_REVISION,
                  scope='completePinnedPostboxSourceClosure', originalSourcesModified=False,
                  installedHostCompatibilityVerified=False, files=entries)
    Path(manifest_path).parent.mkdir(parents=True, exist_ok=True)
    Path(manifest_path).write_text(json.dumps(result, indent=2) + chr(10), encoding='utf-8')
    return result


def project_spec(checkout, test_file, output):
    checkout, test_file, output = map(lambda p: Path(p).resolve(), (checkout, test_file, output))
    targets = {}
    modulemaps = output / 'modulemaps'
    modulemaps.mkdir(parents=True, exist_ok=True)
    common = dict(CODE_SIGNING_ALLOWED='YES', CODE_SIGN_IDENTITY='-', GENERATE_INFOPLIST_FILE='YES',
                  CLANG_ENABLE_MODULES='YES', CLANG_ENABLE_OBJC_ARC='YES', SWIFT_VERSION='5.0',
                  SWIFT_OPTIMIZATION_LEVEL='-Onone', TARGETED_DEVICE_FAMILY='1,2')
    for name, relative in C_MODULES.items():
        source_root = checkout / relative
        sources = [dict(path=str(p), headerVisibility='private') if p.suffix == '.h' else str(p)
                   for p in sorted((source_root / 'Sources').rglob('*')) if p.suffix in ('.m', '.c', '.h')]
        public_headers = sorted((source_root / 'PublicHeaders').rglob('*.h'))
        sources += [dict(path=str(p), headerVisibility='public') for p in public_headers]
        if not sources:
            raise ValueError('empty real C module: ' + name)
        build = (source_root / 'BUILD').read_text(encoding='utf-8')
        copts = re.search(r'copts\s*=\s*\[(.*?)\]', build, re.S)
        flags = re.findall(r'^\s*"([^"]+)",?\s*$', copts[1], re.M) if copts else []
        settings = dict(MACH_O_TYPE='staticlib', DEFINES_MODULE='YES', PRODUCT_MODULE_NAME=name,
                        HEADER_SEARCH_PATHS=['$(inherited)', str(source_root / 'PublicHeaders')],
                        OTHER_CFLAGS=['$(inherited)', *flags])
        if not public_headers:
            raise ValueError('real C module has no public headers: ' + name)
        modulemap = modulemaps / (name + '.modulemap')
        modulemap.write_text('framework module ' + name + ' {\n'
            + ''.join('  header "' + p.name + '"\n' for p in public_headers) + '  export *\n}\n', encoding='utf-8')
        settings['MODULEMAP_FILE'] = str(modulemap)
        dependencies = [dict(sdk='Foundation.framework')]
        if name == 'Crc32': dependencies.append(dict(sdk='libz.tbd'))
        if name == 'sqlcipher': dependencies.append(dict(sdk='Security.framework'))
        targets[name] = dict(type='framework', platform='iOS', sources=sources,
                             dependencies=dependencies, settings=dict(base=settings))
    for name, (directories, dependencies) in SWIFT_MODULES.items():
        sources = [str(p) for directory in directories for p in sorted((checkout / directory).rglob('*.swift'))]
        if not sources:
            raise ValueError('empty real Swift module: ' + name)
        settings = dict(MACH_O_TYPE='staticlib', DEFINES_MODULE='YES', PRODUCT_MODULE_NAME=name)
        if name == 'Postbox': settings['SWIFT_TREAT_WARNINGS_AS_ERRORS'] = 'YES'
        targets[name] = dict(type='framework', platform='iOS', sources=sources,
                             dependencies=[dict(target=dep) for dep in dependencies], settings=dict(base=settings))
    repository = Path(__file__).resolve().parents[2]
    targets[SCHEME] = dict(type='application', platform='iOS',
        sources=[str(repository / 'tests/ui/ImageFrameworkHarness.m')],
        settings=dict(base=dict(INFOPLIST_KEY_UILaunchScreen_Generation='YES')))
    targets[TARGET] = dict(type='bundle.unit-test', platform='iOS', sources=[str(test_file)],
        dependencies=[dict(target=SCHEME), dict(target='Postbox'), dict(target='SwiftSignalKit')])
    return dict(name=SCHEME, options=dict(bundleIdPrefix='dev.local.cachekeeper.swiftgram',
        deploymentTarget=dict(iOS='16.0')), settings=dict(base=common), targets=targets,
        schemes={SCHEME: dict(build=dict(targets={SCHEME: 'all'}), test=dict(targets=[TARGET]))})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--checkout', type=Path, required=True)
    parser.add_argument('--test-file', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    verify_sources(args.checkout, args.output / 'source-inputs.json')
    spec = project_spec(args.checkout, args.test_file, args.output)
    (args.output / 'project.json').write_text(json.dumps(spec, indent=2) + '\n', encoding='utf-8')


if __name__ == '__main__':
    main()
