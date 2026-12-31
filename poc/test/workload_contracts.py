#!/usr/bin/env python3
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 420eaac3-a0d5-4866-a81d-a8f95bd07f88
"""Each namespace deletion in a workload file has a timeout. Each curl command of a
wait in a guest script has a time limit. Each scenario call that a service must
accept shows the URL and the HTTP status if the service rejects it. Each Kubernetes
manifest uses the field names of the Kubernetes API. Bash can read each command block
of the demo guide."""
import os
import re
import subprocess
import unittest
from pathlib import Path

from bash_contract_support import find_usable_bash

ROOT = Path(__file__).resolve().parents[1]
HELPERS = ROOT / 'test/amisad-scenario.sh'
SCENARIOS = ROOT / 'test/ubuntu.server.24'
BASH = find_usable_bash()
TIMEOUT = re.compile(r'\s--timeout=\d+s(\s|"|$)')


def namespace_deletions(text):
    """The (line number, line) pairs that delete a namespace with kubectl."""
    return [(number, line) for number, line in enumerate(text.splitlines(), 1)
            if 'delete namespace' in line]


def unlimited_wait_requests(text):
    """The (line number, line) pairs with a curl command that has no time limit, in a
    loop that sleeps or for the /health page of a service. An amisad_curl call is not
    in the result, because its failure stops the scenario immediately."""
    found, loops = [], []
    for number, line in enumerate(text.splitlines(), 1):
        if re.match(r'\s*#', line):
            continue
        if re.search(r'\bdo\s*$', line):
            loops.append({'sleeps': False, 'requests': []})
        elif re.match(r'\s*done\b', line):
            loop = loops.pop()
            found += loop['requests'] if loop['sleeps'] else []
        elif re.match(r'\s*sleep\b', line) and loops:
            loops[-1]['sleeps'] = True
        if re.search(r'\bcurl\b', line) and '--max-time' not in line:
            if '/health"' in line:
                found.append((number, line))
            elif loops:
                loops[-1]['requests'].append((number, line))
    return found


class NamespaceDeletion(unittest.TestCase):
    def test_every_namespace_deletion_carries_a_timeout(self):
        files = sorted((ROOT / 'config').glob('**/workloads.yml'))
        self.assertTrue(files, 'no workloads.yml under poc/config')
        offenders = []
        for path in files:
            for number, line in namespace_deletions(path.read_text(encoding='utf-8')):
                if not TIMEOUT.search(line):
                    offenders.append(f'{path.relative_to(ROOT)}:{number}: {line.strip()}')
        self.assertEqual([], offenders,
                         'a namespace deletion without --timeout holds the lane on a namespace '
                         'stuck in Terminating:\n' + '\n'.join(offenders))


class WaitRequest(unittest.TestCase):
    def test_each_curl_command_of_a_wait_has_a_time_limit(self):
        files = [HELPERS, *sorted(SCENARIOS.glob('*.sh'))]
        self.assertGreater(len(files), 10, 'the guest scripts are missing')
        offenders = [f'{path.relative_to(ROOT)}:{number}: {line.strip()}' for path in files
                     for number, line in unlimited_wait_requests(path.read_text(encoding='utf-8'))]
        self.assertEqual([], offenders,
                         'a request without --max-time holds the scenario if the address gives no response:\n'
                         + '\n'.join(offenders))


class ScenarioCall(unittest.TestCase):
    def test_only_a_wait_uses_curl_without_the_status_of_a_failure(self):
        files = sorted(SCENARIOS.glob('ubuntu.server.24.amisad-core.s*.sh'))
        self.assertEqual(10, len(files))
        offenders = [f'{path.name}:{number}: {line.strip()}' for path in files
                     for number, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1)
                     if re.search(r'(?<!_)\bcurl -\w*f', line) and '--max-time' not in line]
        self.assertEqual([], offenders,
                         'curl -f stops the scenario without the URL, the status and the reply. Use amisad_curl:\n'
                         + '\n'.join(offenders))

    @unittest.skipUnless(BASH, 'A Bash interpreter on the native file system is required for guest shell contracts')
    def test_a_refused_call_shows_the_url_and_the_status(self):
        script = SCENARIOS / 'ubuntu.server.24.amisad-core.s009.suppression.sh'
        calls = script.read_text(encoding='utf-8').split('for _ in $(seq 1 6); do\n', 1)[1].split('\ndone\n', 1)[0]
        # As curl does, the stub gives no output for a rejected request with
        # -f.
        stub = 'curl() { case " $* " in *" -sf "*) return 22 ;; esac; printf \'{"error":"fixture"}\\n503\'; }\n'
        result = subprocess.run([BASH, '-c', f'set -euo pipefail\n{stub}. "$1"\n{calls}', 'fixture', HELPERS.as_posix()],
                                env={**os.environ, 'INSIGHTS': 'http://192.0.2.20:30085'},
                                stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
        self.assertNotEqual(0, result.returncode)
        self.assertIn('http://192.0.2.20:30085/v1/insights/record', result.stderr)
        self.assertIn('HTTP 503', result.stderr)


class KubernetesFieldName(unittest.TestCase):
    """The Kubernetes API has no field name with an underscore. It rejects or ignores
    such a field, and the Service then has no correct target port."""

    def test_each_chart_uses_the_field_names_of_the_api(self):
        charts = sorted((ROOT / 'workloads/services').glob('*/templates/*.yml'))
        self.assertGreater(len(charts), 5, 'the charts are missing')
        for chart in charts:
            with self.subTest(chart=chart.name):
                text = chart.read_text(encoding='utf-8')
                self.assertEqual([], re.findall(r'(?m)^\s*(?:- )?([a-z][a-z0-9]*(?:_[a-z0-9]+)+):', text))
                self.assertIn('targetPort: {{ .Values.port }}', text)

    def test_the_deploy_step_sets_the_node_port_and_its_target(self):
        deploy = (SCENARIOS / 'ubuntu.server.24.amisad-core.deploy.sh').read_text(encoding='utf-8')
        self.assertIn(r'\"port\":8080,\"targetPort\":8080,\"nodePort\":', deploy)


class DemoGuide(unittest.TestCase):
    @unittest.skipUnless(BASH, 'A Bash interpreter on the native file system is required for guest shell contracts')
    def test_bash_can_read_each_command_block(self):
        guide = (ROOT / 'demo.md').read_text(encoding='utf-8')
        blocks = re.findall(r'(?ms)^```bash\n(.*?)^```$', guide)
        self.assertGreater(len(blocks), 10, 'the command blocks are missing')
        for block in blocks:
            with self.subTest(block=block.split('\n', 1)[0]):
                # The reader replaces a placeholder such as <case_id> with a value.
                commands = re.sub(r'<[\w.-]+>', 'value', block)
                result = subprocess.run([BASH, '-n'], input=commands.encode(), capture_output=True, timeout=10)
                self.assertEqual(0, result.returncode, result.stderr.decode(errors='replace'))


if __name__ == '__main__':
    unittest.main()
