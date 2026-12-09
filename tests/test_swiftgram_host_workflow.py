"""Verify the explicit public-source experiment cannot build or publish a product."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


def jobs(source):
    result = {}
    inside = False
    current = None
    for line in source.splitlines():
        if line == 'jobs:':
            inside = True
            continue
        if not inside:
            continue
        match = re.fullmatch(r'  ([a-z][a-z-]*):', line)
        if match:
            current = match.group(1)
            result[current] = {'needs': [], 'if': None}
        elif current and line.startswith('    if: '):
            result[current]['if'] = line.removeprefix('    if: ')
        elif current and line.startswith('    needs: '):
            result[current]['needs'] = [part.strip() for part in line.removeprefix('    needs: ').strip('[]').split(',')]
    return result


def condition(expression, *, host, native, event, ref):
    if expression is None:
        return True
    values = {'inputs.swiftgram_host_only': host, 'inputs.native_only': native,
              'github.event_name': event, 'github.ref': ref}
    for key, value in values.items():
        expression = expression.replace(key, repr(value))
    expression = expression.replace('&&', ' and ').replace('||', ' or ')
    expression = re.sub(r'\btrue\b', 'True', expression)
    expression = re.sub(r'\bfalse\b', 'False', expression)
    return eval(expression, {'__builtins__': {}}, {})


def scheduled(source, **context):
    graph = jobs(source)
    scheduled_jobs = set()
    for _ in graph:
        for name, row in graph.items():
            if all(parent in scheduled_jobs for parent in row['needs']) and condition(row['if'], **context):
                scheduled_jobs.add(name)
    return scheduled_jobs


class SwiftgramHostWorkflowTests(unittest.TestCase):
    def setUp(self):
        self.source = (ROOT / '.github/workflows/build.yml').read_text(encoding='utf-8')

    def test_explicit_experiment_is_only_scheduled_job_even_on_release_branch(self):
        for ref in ['refs/heads/main', 'refs/heads/master', 'refs/heads/codex/apple-native-validation-20261207']:
            for native in [False, True]:
                with self.subTest(ref=ref, native=native):
                    self.assertEqual(scheduled(self.source, host=True, native=native, event='workflow_dispatch', ref=ref), {'swiftgram-host'})

    def test_default_full_and_native_job_graphs_are_preserved(self):
        full = {'image-sdk-matrix', 'image-framework', 'collection', 'native', 'uikit', 'build', 'release', 'search-ownership'}
        self.assertEqual(scheduled(self.source, host=False, native=False, event='workflow_dispatch', ref='refs/heads/main'), full)
        self.assertEqual(scheduled(self.source, host=False, native=True, event='workflow_dispatch', ref='refs/heads/main'), {'collection', 'native'})
        self.assertNotIn('swiftgram-host', scheduled(self.source, host=False, native=False, event='pull_request', ref='refs/pull/1/merge'))
        self.assertIn('search-ownership', jobs(self.source)['release']['needs'])

    def test_removed_host_gate_exposes_product_job_in_negative_control(self):
        graph = jobs(self.source)
        for name in ['image-sdk-matrix', 'collection', 'build']:
            old = graph[name]['if']
            self.assertIsNotNone(old)
            new = old.replace('inputs.swiftgram_host_only != true && ', '').replace('inputs.swiftgram_host_only != true', 'true')
            start = self.source.index('  ' + name + ':\n')
            prefix, block = self.source[:start], self.source[start:]
            mutant = prefix + block.replace('    if: ' + old + '\n', '    if: ' + new + '\n', 1)
            self.assertIn(name, scheduled(mutant, host=True, native=False, event='workflow_dispatch', ref='refs/heads/main'))

    def test_original_concurrency_and_read_only_permissions_remain(self):
        self.assertIn("  group: cachekeeper-${{ github.ref }}-${{ inputs.native_only == true && 'native' || 'full' }}", self.source)
        self.assertIn('permissions:\n  contents: read', self.source)
        self.assertIn('      swiftgram_host_only:\n', self.source)
        self.assertIn('name: Swiftgram-public-MediaBox-results', self.source)


if __name__ == '__main__':
    unittest.main()
