"""封存目标的身份、摘要和生成 C 表契约；新文件，无旧版本可备份。"""
from copy import deepcopy
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import test_private_dynamic_orchestration as orchestration

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
try:
    import private_dynamic_profiles as profiles
except ModuleNotFoundError:
    profiles = None


class DynamicProfileTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(profiles, 'sealed dynamic target profiles must exist')

    def test_unknown_target_never_falls_back_to_a_known_application(self):
        for target in ('', 'unknown', 'JD-CURRENT', '../jd-current', None, 3):
            with self.subTest(target=target), self.assertRaises(ValueError):
                profiles.get_profile(target)

    def test_digest_uses_canonical_json_and_covers_evidence_and_extra_fields(self):
        source = {'id': 'example', 'methods': [{'selector': 'a:', 'evidence': '依据:1'}], 'fileType': 2}
        canonical = b'{"fileType":2,"id":"example","methods":[{"evidence":"\xe4\xbe\x9d\xe6\x8d\xae:1","selector":"a:"}]}'
        expected = hashlib.sha256(canonical).hexdigest()
        self.assertEqual(profiles.profile_digest(source), expected)
        self.assertEqual(profiles.profile_digest(dict(reversed(list(source.items())))), expected)
        for changed in (dict(source, explanation='新增说明'), dict(source, fileType=6),
                        dict(source, methods=[{'selector': 'a:', 'evidence': '依据:2'}])):
            self.assertNotEqual(profiles.profile_digest(changed), expected)

    def test_lookup_does_not_allow_callers_to_mutate_the_sealed_catalog(self):
        before = deepcopy(profiles.PROFILES['qq-current'])
        loaded = profiles.get_profile('qq-current')
        loaded['methods'][0]['selector'] = 'changed'
        loaded['bundle'] = 'changed'
        self.assertEqual(profiles.get_profile('qq-current'), before)

    def test_legacy_scope_and_current_installation_bindings_are_distinct(self):
        self.assertEqual(profiles.LEGACY_PROFILE, 'jd-r4')
        self.assertEqual(profiles.BATCH_TARGETS, ('gurd-current', 'qq-current', 'jd-current'))
        legacy = profiles.get_profile('jd-r4')
        self.assertEqual([(m['owner'], m['selector'], m['classMethod']) for m in legacy['methods']], [
            ('JDImageCache', 'sharedImageCache', True),
            ('JDImageCache', 'storeImage:imageData:forKey:toDisk:completion:', False),
            ('JDImageCache', 'storeImageDataToDisk:forKey:', False),
        ])
        expected = {
            'gurd-current': ('com.ss.iphone.ugc.Aweme', 'Frameworks/AwemeCore.framework/AwemeCore', 6),
            'qq-current': ('com.tencent.mqq', 'PRIMARY', 2),
            'jd-current': ('com.360buy.jdmobile', 'PRIMARY', 2),
        }
        for target, binding in expected.items():
            profile = profiles.get_profile(target)
            self.assertEqual((profile['bundle'], profile['image'], profile['fileType']), binding)
            self.assertEqual(profile['id'], target)
            self.assertTrue(profile['methods'])
            seen = set()
            for method in profile['methods']:
                self.assertEqual(set(method), {'owner', 'selector', 'classMethod', 'evidence'})
                self.assertIsInstance(method['classMethod'], bool)
                self.assertTrue(method['evidence'])
                key = (method['owner'], method['selector'], method['classMethod'])
                self.assertNotIn(key, seen)
                seen.add(key)

    def test_generated_header_executes_the_same_target_and_method_contract(self):
        (ROOT / 'tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='dynamic-profiles-', dir=ROOT / 'tmp') as directory:
            work = Path(directory)
            header = work / 'targets.h'
            profiles.generate_header(header)
            source = work / 'inspect.c'
            source.write_text(
                '#include <stdio.h>\n#include <stdint.h>\n#include <stddef.h>\n#include <string.h>\n'
                'typedef struct {const char *owner,*selector;int meta;} CKSpec;\n'
                'typedef struct {const char *id,*digest;uint32_t file_type;const CKSpec *specs;size_t count;} CKTarget;\n'
                '#include "targets.h"\nint main(void) {\n'
                'size_t max_methods=0,max_owner=0;\n'
                'for(size_t i=0;i<CK_TARGET_COUNT;i++){const CKTarget *t=&ck_targets[i];\n'
                'if(t->count>max_methods)max_methods=t->count;\n'
                'printf("T|%s|%s|%u|%zu\\n",t->id,t->digest,t->file_type,t->count);\n'
                'for(size_t j=0;j<t->count;j++){const CKSpec *s=&t->specs[j];\n'
                'size_t bytes=strlen(s->owner)+1;if(bytes>max_owner)max_owner=bytes;\n'
                'printf("M|%s|%s|%d\\n",s->owner,s->selector,s->meta);}}\n'
                'return max_methods==CK_TARGET_MAX_METHODS && max_owner==CK_TARGET_MAX_OWNER_BYTES ? 0:1;}\n',
                encoding='utf-8', newline='\n')
            compiler = orchestration._fallback_compiler(work)
            output = work / ('inspect.exe' if os.name == 'nt' else 'inspect')
            built = subprocess.run([compiler, '-std=c11', '-Wall', '-Wextra', '-Werror',
                                    str(source), '-o', str(output)], capture_output=True, text=True, timeout=60)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            result = subprocess.run([str(output)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            lines = result.stdout.splitlines()
            expected = []
            for target in ('jd-r4', 'gurd-current', 'qq-current', 'jd-current'):
                profile = profiles.get_profile(target)
                digest = hashlib.sha256(json.dumps(profile, sort_keys=True, separators=(',', ':'),
                                                    ensure_ascii=False).encode('utf-8')).hexdigest()
                expected.append(f"T|{target}|{digest}|{profile['fileType']}|{len(profile['methods'])}")
                expected.extend(f"M|{m['owner']}|{m['selector']}|{int(m['classMethod'])}"
                                for m in profile['methods'])
            self.assertEqual(lines, expected)
            checked = ROOT / 'scripts/device_collection_sources/private-dynamic-targets.h'
            self.assertEqual(header.read_bytes(), checked.read_bytes(), 'checked-in header must be regenerated')


if __name__ == '__main__':
    unittest.main()
