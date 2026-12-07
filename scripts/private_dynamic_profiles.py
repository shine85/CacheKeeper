"""动态取证目标的唯一来源；只指定读取候选，不授予缓存修改能力。

current 表按当前安装镜像重新查找名称和 ABI，不沿用旧版本偏移或 UUID。
新文件，无旧版本可备份。
"""
from copy import deepcopy
import hashlib
import json
from pathlib import Path


LEGACY_PROFILE = 'jd-r4'
BATCH_TARGETS = ('gurd-current', 'qq-current', 'jd-current')
_FOLLOWTHROUGH = 'packages/采集报告/2026-11-25-final-followthrough/'
_JD_RESOLVED = 'packages/采集报告/2026-12-01-jd-dependencies-465884eae7bf/consumed/result.json:1'
_QQ_METHODS = 'packages/research/qq-import-review-20261126/technical-inputs.json:'


def _method(owner, selector, class_method, evidence):
    return {'owner': owner, 'selector': selector, 'classMethod': class_method, 'evidence': evidence}


def _methods(owner, class_method, evidence_file, selectors):
    return [_method(owner, selector, class_method, f'{evidence_file}:{line}')
            for selector, line in selectors]


def _jd_candidates():
    # 原回执只有 resolved 候选；并未证明三个方法均属于当前 own method table。
    return [_method('JDImageCache', selector, is_class, _JD_RESOLVED)
            for selector, is_class in (
                ('sharedImageCache', True),
                ('storeImage:imageData:forKey:toDisk:completion:', False),
                ('storeImageDataToDisk:forKey:', False))]


PROFILES = {
    'jd-r4': {
        'id': 'jd-r4', 'bundle': 'com.360buy.jdmobile', 'image': 'PRIMARY', 'fileType': 2,
        'evidenceScope': '旧三方法读取契约；resolved 候选不是当前 own method、ABI 或清理能力证明。',
        'methods': _jd_candidates(),
    },
    'gurd-current': {
        'id': 'gurd-current', 'bundle': 'com.ss.iphone.ugc.Aweme',
        'image': 'Frameworks/AwemeCore.framework/AwemeCore', 'fileType': 6,
        'evidenceScope': '旧 41.2.0/412021 方法名仅用于当前安装重新定位；范围、异步完成及写保护未获证明。',
        'methods': [
            _method('IESGurdKit', 'enable', True, 'tmp/implementation-199/douyin-gurd-methods-named.json:1030'),
            _method('IESGurdKit', 'didSetup', True, 'tmp/implementation-199/douyin-gurd-methods-named.json:1260'),
            _method('IESGurdFilePaths', 'cacheRootDirectoryPath', True,
                    'tmp/implementation-199/douyin-gurd-forward-meta-typed.json:478'),
            _method('IESGurdKit', 'clearCacheExceptWhitelist:', True,
                    'tmp/implementation-199/douyin-gurd-methods-named.json:1920'),
            _method('IESGurdFileBusinessManager', 'clearCache:', True,
                    'tmp/implementation-199/douyin-gurd-forward-meta-typed.json:153'),
            _method('IESGurdFileBusinessManager', 'addCacheWhitelistWithAccessKey:channels:', True,
                    'tmp/implementation-199/douyin-gurd-forward-meta-typed.json:112'),
        ] + _methods('IESGurdKit', True, 'tmp/implementation-199/douyin-gurd-methods-named.json', [
            ('sharedInstance', 1000), ('cacheRootDir', 1320),
            ('lockChannel:channel:', 1480), ('unlockChannel:channel:', 1490),
            ('isChannelLocked:channel:', 1500),
        ]) + _methods('IESGurdKit', False, 'tmp/implementation-199/douyin-gurd-methods-named.json', [
            ('lockChannels', 2440), ('setLockChannels:', 2450),
        ]) + _methods('IESGurdFilePaths', True, _FOLLOWTHROUGH + 'gurd-metadata-path-getters.json', [
            ('directoryPathForAccessKey:channel:', 11),
            ('directoryPathForAccessKey:channel:version:', 23),
            ('directoryPathForAccessKey:channel:path:', 35),
            ('directoryPathForAccessKey:channel:version:path:', 47),
            ('inactivePathForAccessKey:channel:', 59),
        ]) + _methods('IESGurdResourceMetadataStorage', True,
                     _FOLLOWTHROUGH + 'gurd-metadata-methods-complete.json', [
            ('copyActiveMetadataDictionary', 26), ('saveActiveMeta:', 35),
            ('deleteActiveMetaForAccessKey:channel:', 44), ('clearAllMetadata', 53),
            ('setupMetadata', 62), ('activeMetadataCache', 89), ('setActiveMetadataCache:', 98),
        ]) + _methods('IESGurdResourceMetadataCache', False,
                     _FOLLOWTHROUGH + 'gurd-metadata-cache-instance-methods-complete.json', [
            ('saveMetadata:', 10), ('deleteMetadataForAccessKey:channel:', 19),
            ('clearAllMetadata', 29), ('copyMetadataDictionary', 39),
            ('objectForKeyedSubscript:', 49), ('setObject:forKeyedSubscript:', 59),
            ('loadMetadataWithConfiguration:metadataClass:', 70),
            ('cacheMetadataInMemory:isDuplicated:', 80), ('metadataDictionary', 110),
            ('setMetadataDictionary:', 120), ('metadataStorage', 130), ('setMetadataStorage:', 140),
        ]) + _methods('IESGurdActivePackageMeta', False,
                     _FOLLOWTHROUGH + 'gurd-metadata-leaf-selected-methods.json', [
            ('accessKey', 7), ('channel', 15), ('packageID', 23),
            ('isMiniApp', 31), ('isGameContainer', 39),
        ]),
    },
    'qq-current': {
        'id': 'qq-current', 'bundle': 'com.tencent.mqq', 'image': 'PRIMARY', 'fileType': 2,
        'evidenceScope': '旧 9.3.86/9.3.86.617 的 SDImageCache own method 名称；不复用旧 UUID、偏移或准入。',
        'methods': [_method('SDImageCache', selector, is_class, _QQ_METHODS + str(line))
                    for selector, is_class, line in (
            ('sharedImageCache', True, 392), ('imageCachePath', True, 407),
            ('init', False, 23), ('cachePathForKey:', False, 53),
            ('storeKeyWithDataToDisk:', False, 69),
            ('storeImage:imageData:forKey:toDisk:', False, 117),
            ('syncStoreImage:forKey:', False, 153), ('clearDisk', False, 287),
            ('storeImage:forKey:', False, 136), ('storeImage:forKey:toDisk:', False, 170),
        )],
    },
    'jd-current': {
        'id': 'jd-current', 'bundle': 'com.360buy.jdmobile', 'image': 'PRIMARY', 'fileType': 2,
        'evidenceScope': 'JDImageCache 为待解析候选；其余名称来自旧 16.1.90/171240，须由当前安装重建 own method/ABI，不能假定继承关系。',
        'methods': _jd_candidates() + _methods('JDSDWebImageCacheManager', True,
                                             _FOLLOWTHROUGH + 'jd-methods-named.json', [
            ('sharedJDSDWebImageCacheManager', 9),
        ]) + _methods('JDSDWebImageCacheManager', False, _FOLLOWTHROUGH + 'jd-methods-named.json', [
            ('clearDisk', 90), ('clearDiskOnCompletion:', 99),
        ]) + _methods('SDImageCache', True, _FOLLOWTHROUGH + 'jd-methods-named.json', [
            ('sharedImageCache', 216),
        ]) + _methods('SDImageCache', False, _FOLLOWTHROUGH + 'jd-methods-named.json', [
            ('initWithNamespace:', 252), ('initWithNamespace:diskCacheDirectory:', 261),
            ('addReadOnlyCachePath:', 279), ('cachePathForKey:inPath:', 288),
            ('defaultCachePathForKey:', 297), ('makeDiskCachePath:', 315),
            ('storeImage:recalculateFromImage:imageData:forKey:toDisk:', 324),
            ('storeImage:recalculateFromImage:imageData:forKey:toDisk:context:', 333),
            ('storeImage:forKey:', 342), ('storeImage:forKey:toDisk:', 351),
            ('storeImageDataToDisk:forKey:', 360), ('diskImageDataBySearchingAllPathsForKey:', 414),
            ('clearDisk', 549), ('clearDiskOnCompletion:', 558),
            ('permanentCachePathForKey:', 657), ('diskImageDataBySearchingAllPathsAndPermanentForKey:', 666),
            ('diskCachePath', 747), ('setDiskCachePath:', 756),
            ('diskPermanentCachePath', 765), ('setDiskPermanentCachePath:', 774),
            ('customPaths', 783), ('setCustomPaths:', 792),
        ]),
    },
}


def get_profile(target):
    if not isinstance(target, str) or target not in PROFILES:
        raise ValueError(f'unknown dynamic target: {target!r}')
    return deepcopy(PROFILES[target])


def profile_digest(profile):
    canonical = json.dumps(profile, sort_keys=True, separators=(',', ':'), ensure_ascii=False)
    return hashlib.sha256(canonical.encode('utf-8')).hexdigest()


def generate_header_text():
    profiles = [get_profile(target) for target in (LEGACY_PROFILE,) + BATCH_TARGETS]
    max_methods = max(len(profile['methods']) for profile in profiles)
    max_owner_bytes = max(len(method['owner'].encode('utf-8')) + 1
                          for profile in profiles for method in profile['methods'])
    lines = [
        '/* Generated by scripts/private_dynamic_profiles.py; do not edit. */',
        '#ifndef CK_PRIVATE_DYNAMIC_TARGETS_H', '#define CK_PRIVATE_DYNAMIC_TARGETS_H', '',
        f'#define CK_TARGET_MAX_METHODS {max_methods}u',
        f'#define CK_TARGET_MAX_OWNER_BYTES {max_owner_bytes}u', '',
    ]
    for index, profile in enumerate(profiles):
        lines.append(f'static const CKSpec ck_target_specs_{index}[] = {{')
        for method in profile['methods']:
            owner, selector = json.dumps(method['owner']), json.dumps(method['selector'])
            lines.append(f'    {{{owner}, {selector}, {int(method["classMethod"])}}},')
        lines.extend(['};', ''])
    lines.append('static const CKTarget ck_targets[] = {')
    for index, profile in enumerate(profiles):
        lines.append(f'    {{{json.dumps(profile["id"])}, "{profile_digest(profile)}", '
                     f'{profile["fileType"]}u, ck_target_specs_{index}, '
                     f'sizeof(ck_target_specs_{index}) / sizeof(ck_target_specs_{index}[0])}},')
    lines.extend(['};', '#define CK_TARGET_COUNT (sizeof(ck_targets) / sizeof(ck_targets[0]))',
                  '', '#endif', ''])
    return '\n'.join(lines)


def generate_header(output):
    Path(output).write_text(generate_header_text(), encoding='utf-8', newline='\n')


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description='Regenerate the sealed C target catalog')
    parser.add_argument('--output', type=Path,
                        default=Path(__file__).parent / 'device_collection_sources/private-dynamic-targets.h')
    generate_header(parser.parse_args().output)
