#!/usr/bin/env python3
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026-2027 by Alisson Sol et al.
# GUID: 426e4f25-bfa3-49ca-b407-28aaf02ecf58
"""Run the thin-image deployment region with private native command fixtures."""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest

from bash_contract_support import find_usable_bash

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'test/ubuntu.server.24/ubuntu.server.24.amisad-core.deploy.sh'
BASH = find_usable_bash()
SERVICES = ['seller-svc', 'resource-svc', 'ads-svc', 'insights-svc', 'platform-svc',
            'audit-svc', 'connect-svc', 'fabric-coordinator', 'identity-mock', 'ledger-svc']
TAGS = [f'amisad/{service}:poc' for service in SERVICES]
REGISTRY_DIGEST = 'sha256:4462e9291b968e7103f505f94c7613450e6939a5e74809470b3984353f116e8e'


@unittest.skipUnless(BASH, 'A Bash interpreter on the native file system is required for guest shell contracts')
class ImageImport(unittest.TestCase):
    def fixture(self, directory):
        root = Path(directory)
        for folder in ('bin', 'target/release', 'contexts'):
            (root / folder).mkdir(parents=True)
        for service in SERVICES:
            (root / 'target/release' / service).write_text(f'fixture binary {service}\n')
        source = SCRIPT.read_text().split('SERVICES="', 1)[1]
        source = 'SERVICES="' + source.split('echo "== expose NodePorts', 1)[0]
        work = shlex.quote((root / 'contexts').as_posix())
        (root / 'case.sh').write_bytes((f'set -euo pipefail\nAMISAD_WORK={work}\n' + source).encode())
        commands = {
            'hostname': 'echo 127.0.0.1',
            'sudo': 'exec "$@"',
            'docker': '''echo "docker $*" >> actions
case "$1" in
build)
    tag="$3"; svc="${tag#amisad/}"; svc="${svc%:poc}"; ctx="$4"
    [ "$svc" != "${FAIL_BUILD:-}" ] || exit 21
    cmp "$ctx/$svc" "target/release/$svc" || exit 31
    grep -q '^FROM gcr.io/distroless/cc-debian12$' "$ctx/Dockerfile" || exit 32
    grep -Fq "ENTRYPOINT [\\"/usr/local/bin/$svc\\"]" "$ctx/Dockerfile" || exit 33
    echo "$tag" >> built
    ;;
save)
    shift
    printf '%s\\n' "$@" | cmp -s - built || exit 34
    printf '%s\\n' "$@"
    [ "${FAIL_SAVE:-0}" = 0 ] || exit 22
    ;;
*) exit 35 ;;
esac''',
            'ctr': '''echo "ctr $*" >> actions
[ "$*" = '-n k8s.io images import -' ] || exit 36
cat > imported
[ "${FAIL_IMPORT:-0}" = 0 ] || exit 23''',
            'helm': '''echo "helm $*" >> actions
[ "$1 $2" = 'upgrade --install' ] || exit 37
cmp -s built imported || exit 38
[ "$(wc -l < imported)" -eq 10 ] || exit 39
[ "$3" != "${FAIL_HELM:-}" ] || exit 24''',
            'kubectl': '''echo "kubectl $*" >> actions
if [ "$3" = wait ] && [[ "$*" == *"deployment/${FAIL_WAIT:-none}"* ]]; then exit 25; fi''',
        }
        for name, body in commands.items():
            path = root / 'bin' / name
            path.write_bytes(('#!/bin/bash\n' + body + '\n').encode())
            path.chmod(0o755)
        return root

    @staticmethod
    def run_fixture(root, **changes):
        # Git Bash starts more than 100 processes for the 10 deployments.
        result = subprocess.run([BASH, '-c', 'export PATH="$PWD/bin:$PATH"; exec "$BASH" case.sh'],
                                cwd=root, env={**os.environ, **changes}, capture_output=True,
                                text=True, timeout=60 if os.name == 'nt' else 12)
        actions = (root / 'actions').read_text().splitlines()
        return result, actions

    def run_registry(self, **changes):
        script = SCRIPT.with_name('ubuntu.server.24.workload.k8s.amisad.sh')
        source = script.read_text().split('REGISTRY_IMAGE=', 1)[1].split('cd "$POC"', 1)[0]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'case.sh').write_bytes(('set -euo pipefail\nREGISTRY_IMAGE=' + source).encode())
            (root / 'bin').mkdir()
            docker = root / 'bin/docker'
            docker.write_bytes(b'''#!/bin/bash
echo "docker $*" >> actions
case "$*" in
    "inspect --type container "*".Id}"*) [ "${EXISTS:-1}" = 1 ] || exit 1; echo original ;;
    "inspect "*".Id}"*) echo "${CURRENT_ID:-original}" ;;
    inspect*PortBindings*) echo "${BIND:-127.0.0.1:5000 }" ;;
    inspect*Mounts*) echo "${VOLUME-images}" ;;
    inspect*State.Running*)
        if [ -f pulled ] && [ -n "${MANUAL_STOP:-}" ]; then echo false; else echo "${RUNNING:-true}"; fi ;;
    inspect*.Image*candidate) echo new-image ;;
    inspect*.Image*) echo container-image ;;
    inspect*) [ "${EXISTS:-1}" = 1 ] ;;
    "image inspect"*new-image) echo "registry@${CANDIDATE_DIGEST:-$DOWNLOAD}" ;;
    "image inspect"*container-image) echo "registry@${CURRENT:-old}" ;;
    "image inspect"*registry:3.1.5)
        [ -f pulled ] || exit 1
        echo "registry@${DOWNLOAD}"
        ;;
    "pull registry@sha256:"*) touch pulled ;;
    "tag registry@sha256:"*" registry:3.1.5") [ -f pulled ] ;;
    create*) echo candidate ;;
    "start candidate") [ -z "${FAIL_START:-}" ] ;;
    "start original") [ "${EXISTS:-1}" = 1 ] ;;
    "rename original registry-previous") [ -z "${NAME_CONFLICT:-}" ] ;;
    "rename candidate registry"|"rename original registry") ;;
    "stop original"|"rm original"|"rm -f candidate"|"rm -fv candidate") ;;
    *) exit 25 ;;
esac
''')
            docker.chmod(0o755)
            curl = root / 'bin/curl'
            curl.write_bytes(b'''#!/bin/bash
echo "curl $*" >> actions
if [ -n "${DELAY:-}" ] && [ ! -f retry ]; then touch retry; exit 7; fi
echo "${HTTP_CODE:-200}"
''')
            curl.chmod(0o755)
            sleep = root / 'bin/sleep'
            sleep.write_bytes(b'#!/bin/bash\nexit 0\n')
            sleep.chmod(0o755)
            return self.run_fixture(root, **{'DOWNLOAD': REGISTRY_DIGEST, **changes})

    def test_registry_checks_for_a_change_during_the_download(self):
        result, actions = self.run_registry(CURRENT_ID='another-container')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any(a.startswith(('docker rename ', 'docker stop ', 'docker start ')) for a in actions))
        result, actions = self.run_registry(MANUAL_STOP='1', HTTP_CODE='503')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('docker start original', actions)
        self.assertNotIn('docker start registry', actions)

    def test_registry_restores_the_previous_container_when_the_new_one_is_not_ready(self):
        for changes, restart in [({}, True), ({'RUNNING': 'false'}, False), ({'BIND': '0.0.0.0:5000 '}, False),
                                 ({'BIND': '127.0.0.1:5000 0.0.0.0:5000 '}, False), ({'FAIL_START': '1'}, True)]:
            with self.subTest(changes=changes):
                result, actions = self.run_registry(HTTP_CODE='503', **changes)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('docker stop original', actions)
                self.assertNotIn('docker rm original', actions)
                restored = actions.index('docker rename original registry')
                self.assertLess(actions.index('docker rm -f candidate'), restored)
                self.assertEqual(actions[restored + 1:], ['docker start original'] if restart else [])
                if 'BIND' in changes:
                    self.assertIn('before a manual start', result.stderr)
                    self.assertIn('when the daemon starts again', result.stderr)
                probes = [a for a in actions if a.startswith('curl ')]
                self.assertEqual(len(probes), 0 if changes.get('FAIL_START') else 10)
                for probe in probes:
                    self.assertIn('--noproxy * --max-time 2 ', probe)
                    self.assertTrue(probe.endswith(' http://127.0.0.1:5000/v2/'))

    def test_registry_keeps_the_previous_container_if_the_tag_changes_or_the_name_is_in_use(self):
        for changes in [{'CANDIDATE_DIGEST': 'changed'}, {'NAME_CONFLICT': '1'}]:
            with self.subTest(changes=changes):
                result, actions = self.run_registry(**changes)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(actions[-1], 'docker rm -f candidate')
                self.assertFalse(any(a.startswith(('docker rm original', 'docker start', 'docker stop')) for a in actions))

    def test_registry_refuses_redirects_on_install_and_reuse(self):
        for changes, cleanup in [({'EXISTS': '0'}, 'docker rm -fv candidate'),
                                 ({'CURRENT': REGISTRY_DIGEST, 'RUNNING': 'false'}, 'docker stop original')]:
            with self.subTest(changes=changes):
                result, actions = self.run_registry(HTTP_CODE='302', **changes)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(actions[-1], cleanup)

    def test_registry_install_and_restart(self):
        result, actions = self.run_registry(EXISTS='0')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f'docker pull registry@{REGISTRY_DIGEST}', actions)
        self.assertIn(f'docker tag registry@{REGISTRY_DIGEST} registry:3.1.5', actions)
        create, = [a for a in actions if a.startswith('docker create ')]
        self.assertIn('-p 127.0.0.1:5000:5000', create)
        self.assertIn('-v /var/lib/registry registry:3.1.5', create)
        self.assertEqual(actions[-3:-1], ['docker rename candidate registry', 'docker start candidate'])
        self.assertIn('http://127.0.0.1:5000/v2/', actions[-1])
        result, actions = self.run_registry(CURRENT=REGISTRY_DIGEST)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(actions[-2], 'docker start original')
        self.assertIn('http://127.0.0.1:5000/v2/', actions[-1])
        self.assertFalse(any(a.startswith(('docker rm ', 'docker pull ', 'docker create ')) for a in actions))

    def test_registry_upgrade_and_loopback_repair_keep_images(self):
        for volume, digest, binding in [('images', 'old', '127.0.0.1:5000 '),
                                        ('/srv/images', REGISTRY_DIGEST, '0.0.0.0:5000 ')]:
            with self.subTest(volume=volume):
                result, actions = self.run_registry(VOLUME=volume, CURRENT=digest, BIND=binding, DELAY='1')
                self.assertEqual(result.returncode, 0, result.stderr)
                create, = [a for a in actions if a.startswith('docker create ')]
                self.assertLess(actions.index(f'docker pull registry@{REGISTRY_DIGEST}'), actions.index(create))
                self.assertIn('-p 127.0.0.1:5000:5000', create)
                self.assertIn(f'-v {volume}:/var/lib/registry registry:3.1.5', create)
                self.assertLess(actions.index('docker rename original registry-previous'), actions.index('docker stop original'))
                self.assertEqual(actions[-6:-3], ['docker stop original',
                                                  'docker rename candidate registry', 'docker start candidate'])
                for probe in actions[-3:-1]:
                    self.assertIn('http://127.0.0.1:5000/v2/', probe)
                self.assertEqual(actions[-1], 'docker rm original')

    def test_registry_upgrade_keeps_the_previous_container_on_error(self):
        for changes in [{'VOLUME': ''}, {'DOWNLOAD': 'unknown'}]:
            with self.subTest(changes=changes):
                result, actions = self.run_registry(**changes)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(any(a.startswith(('docker rm ', 'docker run ', 'docker create ', 'docker stop ', 'docker rename ')) for a in actions))

    def test_all_exact_tags_in_one_archive_before_any_helm(self):
        with tempfile.TemporaryDirectory() as directory:
            root = self.fixture(directory)
            result, actions = self.run_fixture(root)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((root / 'built').read_text().splitlines(), TAGS)
            self.assertEqual((root / 'imported').read_text().splitlines(), TAGS)
            saves = [a for a in actions if a.startswith('docker save ')]
            self.assertEqual(saves, ['docker save ' + ' '.join(TAGS)])
            imports = [a for a in actions if a.startswith('ctr ')]
            self.assertEqual(imports, ['ctr -n k8s.io images import -'])
            builds = [a for a in actions if a.startswith('docker build ')]
            # The private folder of the script contains each build folder.
            self.assertEqual([build.split(' ', 4)[-1] for build in builds],
                             [(root / 'contexts' / f'ctx-{service}').as_posix() for service in SERVICES])
            helms = [a for a in actions if a.startswith('helm ')]
            self.assertEqual(len(helms), 10)
            self.assertLess(actions.index(builds[-1]), actions.index(saves[0]))
            self.assertLess(actions.index(imports[0]), actions.index(helms[0]))
            self.assertLess(actions.index(saves[0]), actions.index(helms[0]))
            for service, helm in zip(SERVICES, helms):
                self.assertIn(f'upgrade --install {service} workloads/services/{service}', helm)
                self.assertIn(f'--set image=amisad/{service}:poc --set pull_policy=Never', helm)
                self.assertIn('--namespace amisad --create-namespace', helm)
                durable = service in ('ledger-svc', 'seller-svc', 'resource-svc')
                self.assertEqual('database_url=' in helm, durable)
                # The pod makes the URL from the per-build Secret. The release contains no password.
                self.assertEqual('--set-string database_url=postgres://amisad:$(AMISAD_DB_PASSWORD)@$(NODE_IP):5432/amisad'
                                 ' --set-string database_password_secret=amisad-database' in helm, durable, helm)
                self.assertEqual('database_password_secret=' in helm, durable, helm)
                # That URL is the only one of the release, thus no other has a
                # password.
                self.assertEqual(helm.count('postgres://'), 1 if durable else 0, helm)
                # The ledger and the services that append to it read the per-build ledger write token.
                writer = service in ('ledger-svc', 'seller-svc', 'fabric-coordinator', 'platform-svc')
                self.assertEqual(helm.endswith(' --set-string ledger_write_secret=amisad-ledger-write'), writer, helm)
                self.assertEqual('ledger_write_secret=' in helm, writer, helm)
            waits = [a for a in actions if ' wait ' in a]
            self.assertEqual(waits, [f'kubectl -n amisad wait --for=condition=available deployment/{service} --timeout=600s'
                                     for service in SERVICES])
            self.assertEqual(list((root / 'contexts').iterdir()), [])

    def test_each_build_failure_prevents_export_import_and_deploy(self):
        for service in SERVICES:
            with self.subTest(service=service), tempfile.TemporaryDirectory() as directory:
                root = self.fixture(directory)
                result, actions = self.run_fixture(root, FAIL_BUILD=service)
                self.assertEqual(result.returncode, 21, result.stderr)
                self.assertFalse(any(a.startswith(('docker save ', 'ctr ', 'helm ', 'kubectl '))
                                     for a in actions))

    def test_save_failure_cannot_be_hidden_by_successful_import(self):
        with tempfile.TemporaryDirectory() as directory:
            root = self.fixture(directory)
            result, actions = self.run_fixture(root, FAIL_SAVE='1')
            self.assertEqual(result.returncode, 22, result.stderr)
            self.assertTrue(any(a.startswith('ctr ') for a in actions))
            self.assertFalse(any(a.startswith(('helm ', 'kubectl ')) for a in actions))

    def test_import_failure_prevents_every_deployment(self):
        with tempfile.TemporaryDirectory() as directory:
            root = self.fixture(directory)
            result, actions = self.run_fixture(root, FAIL_IMPORT='1')
            self.assertEqual(result.returncode, 23, result.stderr)
            self.assertFalse(any(a.startswith(('helm ', 'kubectl ')) for a in actions))

    def test_helm_failure_still_stops_before_availability_success(self):
        with tempfile.TemporaryDirectory() as directory:
            root = self.fixture(directory)
            result, actions = self.run_fixture(root, FAIL_HELM='seller-svc')
            self.assertEqual(result.returncode, 24, result.stderr)
            self.assertEqual(len([a for a in actions if a.startswith('helm ')]), 1)
            self.assertFalse(any(' wait ' in a for a in actions))

    def test_availability_failure_retains_cluster_diagnostics(self):
        for service in ('seller-svc', 'ledger-svc'):
            with self.subTest(service=service), tempfile.TemporaryDirectory() as directory:
                root = self.fixture(directory)
                result, actions = self.run_fixture(root, FAIL_WAIT=service)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(f'{service} did not become available', result.stderr)
                for diagnostic in ('get pods -o wide', f'describe deployment/{service}',
                                   f'logs deployment/{service}', 'get events --sort-by=.lastTimestamp'):
                    self.assertTrue(any(diagnostic in a for a in actions), diagnostic)


if __name__ == '__main__':
    unittest.main()
