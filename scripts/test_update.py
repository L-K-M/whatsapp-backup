import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


class UpdateTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        shutil.copy(Path(__file__).resolve().parents[1] / "update.sh", self.root)
        (self.root / ".env").touch()
        self.stub("git", "exit 0")
        self.stub("docker", 'echo "docker $*" >> calls; exit "${BUILD_STATUS:-0}"')
        self.stub("midclt", """
echo "midclt $*" >> calls
case "$2" in
  app.query) echo "${COUNT:-1}" ;;
  app.config) printf '{"include":["%s/docker-compose.yml"]}\\n' "${PROJECT_DIR:-$PWD}" ;;
  -j) exit "${START_STATUS:-0}" ;;
  *) exit 1 ;;
esac
""")

    def stub(self, name, body):
        path = self.root / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    def update(self, **settings):
        result = subprocess.run(
            ["bash", "update.sh"], cwd=self.root, capture_output=True, text=True,
            env={"PATH": f"{self.root}:{os.environ['PATH']}", **settings},
        )
        calls = (self.root / "calls").read_text().splitlines()
        actions = [line for line in calls if line.startswith(("docker ", "midclt call -j "))]
        return result, actions

    def test_truenas_owns_restart(self):
        result, actions = self.update()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(actions, [
            "docker compose -p ix-whatsapp-backup build --no-cache --pull",
            "midclt call -j app.start whatsapp-backup",
        ])

    def test_unmanaged_compose(self):
        result, actions = self.update(COUNT="0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(actions, [
            "docker compose build --no-cache --pull",
            "docker compose down",
            "docker compose up -d",
        ])

    def test_uncertain_ownership_stops_before_build(self):
        for settings in [{"PROJECT_DIR": "/another"}, {"COUNT": "invalid"}]:
            with self.subTest(settings=settings):
                result, actions = self.update(**settings)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(actions, [])

    def test_failed_build_leaves_truenas_running(self):
        result, actions = self.update(BUILD_STATUS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(actions, ["docker compose -p ix-whatsapp-backup build --no-cache --pull"])

    def test_failed_start_does_not_fall_back_to_compose(self):
        result, actions = self.update(START_STATUS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(actions[-1], "midclt call -j app.start whatsapp-backup")
        self.assertNotIn("Updated and restarted", result.stdout)
