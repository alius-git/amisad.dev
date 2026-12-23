#!/usr/bin/env python3
# LICENSEURI https://yuruna.link/license
# Copyright (c) 2026 by Alisson Sol et al.
# GUID: 426e4f25-bfa3-49ca-b407-28aaf02ecf58
"""Run the thin-image deployment region with private native command fixtures."""
import os
from pathlib import Path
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
        source = source.replace('/tmp/ctx-', root.as_posix() + '/contexts/ctx-')
        (root / 'case.sh').write_bytes(('set -euo pipefail\n' + source).encode())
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
    for tag in "$@"; do grep -Fxq "$tag" built || exit 34; done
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
while read -r tag; do grep -Fxq "$tag" imported || exit 38; done < built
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
        result = subprocess.run([BASH, '-c', 'export PATH="$PWD/bin:$PATH"; exec "$BASH" case.sh'],
                                cwd=root, env={**os.environ, **changes}, capture_output=True,
                                text=True, timeout=12)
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
    inspect*PortBindings*) echo "${BIND:-127.0.0.1:5000 }" ;;
    inspect*Mounts*) echo "${VOLUME-images}" ;;
    inspect*.Image*) echo container-image ;;
    inspect*) [ "${EXISTS:-1}" = 1 ] ;;
    "image inspect"*container-image) echo "registry@${CURRENT:-old}" ;;
    "image inspect"*registry:3.1.5)
        [ -f pulled ] || exit 1
        echo "registry@${DOWNLOAD}"
        ;;
    pull*) touch pulled ;;
    "start registry") [ "${EXISTS:-1}" = 1 ] ;;
    "rm -f registry"|run*) ;;
    *) exit 25 ;;
esac
''')
            docker.chmod(0o755)
            return self.run_fixture(root, **{'DOWNLOAD': REGISTRY_DIGEST, **changes})

    def test_registry_install_and_restart(self):
        result, actions = self.run_registry(EXISTS='0')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('docker pull registry:3.1.5', actions)
        self.assertIn('-p 127.0.0.1:5000:5000', actions[-1])
        self.assertIn('-v /var/lib/registry registry:3.1.5', actions[-1])
        result, actions = self.run_registry(CURRENT=REGISTRY_DIGEST)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(actions[-1], 'docker start registry')
        self.assertFalse(any(a.startswith(('docker rm ', 'docker pull ')) for a in actions))

    def test_registry_upgrade_and_loopback_repair_keep_images(self):
        for volume, digest, binding in [('images', 'old', '127.0.0.1:5000 '),
                                        ('/srv/images', REGISTRY_DIGEST, '0.0.0.0:5000 ')]:
            with self.subTest(volume=volume):
                result, actions = self.run_registry(VOLUME=volume, CURRENT=digest, BIND=binding)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertLess(actions.index('docker pull registry:3.1.5'), actions.index('docker rm -f registry'))
                self.assertIn('-p 127.0.0.1:5000:5000', actions[-1])
                self.assertIn(f'-v {volume}:/var/lib/registry registry:3.1.5', actions[-1])

    def test_registry_upgrade_keeps_the_previous_container_on_error(self):
        for changes in [{'VOLUME': ''}, {'DOWNLOAD': 'unknown'}]:
            with self.subTest(changes=changes):
                result, actions = self.run_registry(**changes)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(any(a.startswith(('docker rm ', 'docker run ')) for a in actions))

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
            self.assertEqual(len(builds), 10)
            helms = [a for a in actions if a.startswith('helm ')]
            self.assertEqual(len(helms), 10)
            self.assertLess(actions.index(builds[-1]), actions.index(saves[0]))
            self.assertLess(actions.index(imports[0]), actions.index(helms[0]))
            self.assertLess(actions.index(saves[0]), actions.index(helms[0]))
            for service, helm in zip(SERVICES, helms):
                self.assertIn(f'upgrade --install {service} workloads/services/{service}', helm)
                self.assertIn(f'--set image=amisad/{service}:poc --set pullPolicy=Never', helm)
                self.assertIn('--namespace amisad --create-namespace', helm)
                durable = service in ('ledger-svc', 'seller-svc', 'resource-svc')
                self.assertEqual('databaseUrl=' in helm, durable)
                # The pod builds the URL from the per-build Secret; the release carries no password.
                self.assertEqual('--set-string databaseUrl=postgres://amisad:$(AMISAD_DB_PASSWORD)@$(NODE_IP):5432/amisad'
                                 ' --set-string databasePasswordSecret=amisad-database' in helm, durable, helm)
                self.assertEqual('databasePasswordSecret=' in helm, durable, helm)
                # That URL is the release's only one, so no other carries a password.
                self.assertEqual(helm.count('postgres://'), 1 if durable else 0, helm)
                # The ledger and the services that append to it read the per-build ledger write token.
                writer = service in ('ledger-svc', 'seller-svc', 'fabric-coordinator', 'platform-svc')
                self.assertEqual(helm.endswith(' --set-string ledgerWriteSecret=amisad-ledger-write'), writer, helm)
                self.assertEqual('ledgerWriteSecret=' in helm, writer, helm)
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
                self.assertIn(f'{service} never became available', result.stderr)
                for diagnostic in ('get pods -o wide', f'describe deployment/{service}',
                                   f'logs deployment/{service}', 'get events --sort-by=.lastTimestamp'):
                    self.assertTrue(any(diagnostic in a for a in actions), diagnostic)


if __name__ == '__main__':
    unittest.main()
