"""Offline, hermetic unit tests for bundx-init and install.sh."""

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
BIN_SCRIPT = REPO_ROOT / "bin" / "bundx-init"
INSTALL_SCRIPT = REPO_ROOT / "install.sh"
NODE_BIN_DIR = str(Path(shutil.which("node") or "/usr/bin/node").parent)


def make_executable(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


class BundxInitTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="bundx-init-test-")
        self.tmp = Path(self._tmp.name)
        self.home = self.tmp / "home"
        self.fake_bin = self.tmp / "fake-bin"
        self.caddy_log = self.tmp / "caddy.log"
        self.next_log = self.tmp / "next.log"
        self.home.mkdir(parents=True, exist_ok=True)
        self.fake_bin.mkdir(parents=True, exist_ok=True)

        # Mock caddy CLI: logs invocations and optionally fails on validate.
        make_executable(
            self.fake_bin / "caddy",
            f"""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> '{self.caddy_log}'
if [[ "${{1:-}}" == "validate" && "${{MOCK_CADDY_FAIL_VALIDATE:-0}}" == "1" ]]; then
  echo "mock caddy validation error" >&2
  exit 1
fi
exit 0
""",
        )

        # Mock pgrep: controlled via MOCK_CADDY_RUNNING=1|0
        make_executable(
            self.fake_bin / "pgrep",
            """#!/usr/bin/env bash
if [[ "${MOCK_CADDY_RUNNING:-0}" == "1" ]]; then
  exit 0
fi
exit 1
""",
        )

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def base_env(self, home: Path | None = None, extra: dict[str, str] | None = None) -> dict[str, str]:
        env = {
            "PATH": f"{self.fake_bin}:{NODE_BIN_DIR}:/usr/local/bin:/usr/bin:/bin",
            "HOME": str(home or self.home),
        }
        if extra:
            env.update(extra)
        return env

    def make_next_project(
        self,
        name: str = "my-next-app",
        pkg_override: dict | None = None,
        next_config_name: str | None = None,
        next_config_body: str | None = None,
    ) -> Path:
        proj = self.tmp / "projects" / name
        proj.mkdir(parents=True, exist_ok=True)
        pkg = pkg_override or {
            "name": name,
            "private": True,
            "scripts": {"dev": "next dev", "build": "next build"},
            "dependencies": {"next": "16.2.1", "react": "19.2.0"},
        }
        (proj / "package.json").write_text(json.dumps(pkg, indent=2) + "\n", encoding="utf-8")
        if next_config_name and next_config_body is not None:
            (proj / next_config_name).write_text(next_config_body, encoding="utf-8")
        return proj

    def run_bundx(
        self,
        args: list[str],
        home: Path | None = None,
        extra: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", "--", str(BIN_SCRIPT), *args],
            env=self.base_env(home=home, extra=extra),
            capture_output=True,
            text=True,
            check=False,
        )

    def test_help_flag(self) -> None:
        res = self.run_bundx(["--help"])
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("bundx-init <next-project-dir>", res.stdout)
        self.assertFalse((self.home / ".local").exists())

    def test_validation_error_paths(self) -> None:
        # Missing argument
        self.assertNotEqual(self.run_bundx([]).returncode, 0)
        # Non-existent dir
        self.assertNotEqual(self.run_bundx([str(self.tmp / "missing")]).returncode, 0)
        # Missing package.json
        empty_dir = self.tmp / "no-pkg"
        empty_dir.mkdir()
        self.assertNotEqual(self.run_bundx([str(empty_dir)]).returncode, 0)
        # Non-Next package.json
        non_next = self.make_next_project(
            "non-next",
            pkg_override={"name": "non-next", "dependencies": {"react": "19.0.0"}},
        )
        self.assertNotEqual(self.run_bundx([str(non_next)]).returncode, 0)
        # Invalid JSON package.json
        bad_json = self.tmp / "bad-json"
        bad_json.mkdir()
        (bad_json / "package.json").write_text("{not valid json", encoding="utf-8")
        self.assertNotEqual(self.run_bundx([str(bad_json)]).returncode, 0)
        # Empty slug directory
        bad_slug = self.make_next_project("---")
        self.assertNotEqual(self.run_bundx([str(bad_slug)]).returncode, 0)
        # >63 char DNS label slug
        long_slug = self.make_next_project("a" * 64)
        self.assertNotEqual(self.run_bundx([str(long_slug)]).returncode, 0)
        # Verify none of those created a Caddyfile
        self.assertFalse((self.home / ".local" / "etc" / "Caddyfile").exists())

    def test_fresh_next_project_and_caddy_start(self) -> None:
        proj = self.make_next_project("My_Cool.App")
        res = self.run_bundx([str(proj)], extra={"MOCK_CADDY_RUNNING": "0"})
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("https://my-cool-app.localhost", res.stdout)

        caddyfile = self.home / ".local" / "etc" / "Caddyfile"
        snippet = self.home / ".local" / "etc" / "caddy" / "dev-sites" / "my-cool-app.caddy"
        self.assertTrue(caddyfile.is_file())
        self.assertTrue(snippet.is_file())
        self.assertIn(f"import {self.home}/.local/etc/caddy/dev-sites/*.caddy", caddyfile.read_text(encoding="utf-8"))
        self.assertIn("my-cool-app.localhost {", snippet.read_text(encoding="utf-8"))

        pkg = json.loads((proj / "package.json").read_text(encoding="utf-8"))
        self.assertEqual(pkg["scripts"]["dev"], "node scripts/dev-localhost.mjs")
        self.assertEqual(pkg["scripts"]["dev:raw"], "next dev")
        self.assertEqual(pkg["scripts"]["dev:info"], "node scripts/dev-localhost-info.mjs")

        next_cfg = (proj / "next.config.mjs").read_text(encoding="utf-8")
        self.assertIn('allowedDevOrigins: ["my-cool-app.localhost", "*.localhost"]', next_cfg)

        calls = self.caddy_log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(calls), 4)
        self.assertTrue(calls[0].startswith("validate "))
        self.assertTrue(calls[1].startswith("start "))
        self.assertTrue(calls[2].startswith("validate "))
        self.assertTrue(calls[3].startswith("reload "))

    def test_idempotency_preserves_custom_caddyfile_and_dev_raw_when_running(self) -> None:
        caddyfile = self.home / ".local" / "etc" / "Caddyfile"
        caddyfile.parent.mkdir(parents=True, exist_ok=True)
        caddyfile.write_text("existing.localhost {\n\trespond \"ok\"\n}\n\n\n", encoding="utf-8")

        proj = self.make_next_project(
            "idemp-app",
            next_config_name="next.config.ts",
            next_config_body='import type { NextConfig } from "next";\nconst nextConfig: NextConfig = {\n  reactStrictMode: true,\n};\nexport default nextConfig;\n',
        )

        res1 = self.run_bundx([str(proj)], extra={"MOCK_CADDY_RUNNING": "1"})
        self.assertEqual(res1.returncode, 0, res1.stderr)
        first_caddy = caddyfile.read_text(encoding="utf-8")

        res2 = self.run_bundx([str(proj)], extra={"MOCK_CADDY_RUNNING": "1"})
        self.assertEqual(res2.returncode, 0, res2.stderr)
        second_caddy = caddyfile.read_text(encoding="utf-8")

        self.assertEqual(first_caddy, second_caddy)
        self.assertEqual(second_caddy.count("# Project dev sites"), 1)
        self.assertIn('existing.localhost {', second_caddy)

        pkg = json.loads((proj / "package.json").read_text(encoding="utf-8"))
        self.assertEqual(pkg["scripts"]["dev:raw"], "next dev")

        calls = self.caddy_log.read_text(encoding="utf-8").splitlines()
        self.assertNotIn("start ", "\n".join(calls))
        self.assertTrue(any(c.startswith("reload ") for c in calls))

    def test_patches_js_and_mjs_next_configs(self) -> None:
        js_proj = self.make_next_project(
            "cjs-app",
            next_config_name="next.config.js",
            next_config_body="module.exports = {\n  reactStrictMode: true,\n};\n",
        )
        res_js = self.run_bundx([str(js_proj)], extra={"MOCK_CADDY_RUNNING": "1"})
        self.assertEqual(res_js.returncode, 0, res_js.stderr)
        self.assertIn('allowedDevOrigins: ["cjs-app.localhost", "*.localhost"]', (js_proj / "next.config.js").read_text(encoding="utf-8"))

        mjs_proj = self.make_next_project(
            "esm-app",
            next_config_name="next.config.mjs",
            next_config_body="export default {\n  reactStrictMode: true,\n};\n",
        )
        res_mjs = self.run_bundx([str(mjs_proj)], extra={"MOCK_CADDY_RUNNING": "1"})
        self.assertEqual(res_mjs.returncode, 0, res_mjs.stderr)
        self.assertIn('allowedDevOrigins: ["esm-app.localhost", "*.localhost"]', (mjs_proj / "next.config.mjs").read_text(encoding="utf-8"))

    def test_spaced_home_quotes_caddy_import_and_dev_localhost_scripts(self) -> None:
        spaced_home = self.tmp / "home with spaces"
        spaced_home.mkdir()
        proj = self.make_next_project("spaced-app")

        res = self.run_bundx([str(proj)], home=spaced_home, extra={"MOCK_CADDY_RUNNING": "1"})
        self.assertEqual(res.returncode, 0, res.stderr)

        caddyfile = spaced_home / ".local" / "etc" / "Caddyfile"
        expected_import = f'import "{spaced_home}/.local/etc/caddy/dev-sites/*.caddy"'
        self.assertIn(expected_import, caddyfile.read_text(encoding="utf-8"))

        # Run generated dev-localhost-info.mjs
        info_proc = subprocess.run(
            ["node", "scripts/dev-localhost-info.mjs"],
            cwd=str(proj),
            env=self.base_env(home=spaced_home),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(info_proc.returncode, 0, info_proc.stderr)
        info = json.loads(info_proc.stdout)
        self.assertEqual(info["slug"], "spaced-app")
        self.assertEqual(info["host"], "spaced-app.localhost")
        self.assertEqual(info["url"], "https://spaced-app.localhost")
        self.assertTrue(3300 <= info["port"] < 8300)

        # Run generated dev-localhost.mjs with missing node_modules/.bin/next (ENOENT handled cleanly)
        enoent_proc = subprocess.run(
            ["node", "scripts/dev-localhost.mjs"],
            cwd=str(proj),
            env=self.base_env(home=spaced_home),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(enoent_proc.returncode, 0)
        self.assertIn("Failed to start Next.js", enoent_proc.stderr)

        # Ensure dev-localhost.mjs did NOT duplicate import line in spaced HOME Caddyfile
        self.assertEqual(caddyfile.read_text(encoding="utf-8").count(expected_import), 1)

        # Now add mock <cwd>/node_modules/.bin/next and verify args + env vars
        make_executable(
            proj / "node_modules" / ".bin" / "next",
            f"#!/usr/bin/env bash\nprintf '%s|%s|%s|%s\\n' \"$*\" \"$DEV_HOST\" \"$DEV_URL\" \"$PORT\" > '{self.next_log}'\n",
        )
        ok_proc = subprocess.run(
            ["node", "scripts/dev-localhost.mjs"],
            cwd=str(proj),
            env=self.base_env(home=spaced_home),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(ok_proc.returncode, 0, ok_proc.stderr)
        logged = self.next_log.read_text(encoding="utf-8").strip()
        self.assertEqual(
            logged,
            f"dev --hostname spaced-app.localhost --port {info['port']}|spaced-app.localhost|https://spaced-app.localhost|{info['port']}",
        )

    def test_caddy_validate_failure_aborts_cleanly(self) -> None:
        proj = self.make_next_project("fail-validate")
        res = self.run_bundx([str(proj)], extra={"MOCK_CADDY_FAIL_VALIDATE": "1"})
        self.assertNotEqual(res.returncode, 0)
        self.assertFalse((proj / "scripts" / "dev-localhost.mjs").exists())

    def test_install_sh_offline_scheme_validation_and_atomic_swap(self) -> None:
        # Mock curl parsing past --proto / --proto-redir / --tlsv1.2 to -o <dest>
        make_executable(
            self.fake_bin / "curl",
            f"""#!/usr/bin/env bash
set -euo pipefail
out=""
while (( $# > 0 )); do
  case "$1" in
    -o)
      out="$2"
      shift 2
      ;;
    --proto|--proto-redir)
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done
if [[ "${{MOCK_CURL_FAIL:-0}}" == "1" ]]; then
  echo "network error" >&2
  exit 22
fi
if [[ "${{MOCK_CURL_BAD_SYNTAX:-0}}" == "1" ]]; then
  printf 'if then fi (((' > "$out"
  exit 0
fi
cp -- '{BIN_SCRIPT}' "$out"
""",
        )

        # Reject non-https URL
        bad_url = subprocess.run(
            ["bash", "--", str(INSTALL_SCRIPT)],
            env=self.base_env(extra={"BUNDX_INIT_RAW_URL": "http://example.com/bundx-init"}),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(bad_url.returncode, 0)

        # Valid https install
        ok = subprocess.run(
            ["bash", "--", str(INSTALL_SCRIPT)],
            env=self.base_env(extra={"BUNDX_INIT_RAW_URL": "https://example.com/bundx-init"}),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(ok.returncode, 0, ok.stderr)
        installed = self.home / ".local" / "bin" / "bundx-init"
        self.assertTrue(installed.is_file())
        self.assertTrue(os.access(installed, os.X_OK))
        original_content = installed.read_text(encoding="utf-8")

        # Failing curl must preserve existing binary and leave no leftover temp files
        fail_curl = subprocess.run(
            ["bash", "--", str(INSTALL_SCRIPT)],
            env=self.base_env(
                extra={
                    "BUNDX_INIT_RAW_URL": "https://example.com/bundx-init",
                    "MOCK_CURL_FAIL": "1",
                }
            ),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(fail_curl.returncode, 0)
        self.assertEqual(installed.read_text(encoding="utf-8"), original_content)
        self.assertEqual([p.name for p in installed.parent.iterdir()], ["bundx-init"])

        # Bad bash syntax download must also be rejected without clobbering existing binary
        bad_syntax = subprocess.run(
            ["bash", "--", str(INSTALL_SCRIPT)],
            env=self.base_env(
                extra={
                    "BUNDX_INIT_RAW_URL": "https://example.com/bundx-init",
                    "MOCK_CURL_BAD_SYNTAX": "1",
                }
            ),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(bad_syntax.returncode, 0)
        self.assertEqual(installed.read_text(encoding="utf-8"), original_content)
        self.assertEqual([p.name for p in installed.parent.iterdir()], ["bundx-init"])


if __name__ == "__main__":
    unittest.main()
