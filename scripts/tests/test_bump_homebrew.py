"""Exercise the actual Homebrew workflow shell with no network or git writes."""
import os
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


WORKFLOW = Path(__file__).resolve().parents[2] / ".github/workflows/bump-homebrew.yml"


def step(name):
    yaml = WORKFLOW.read_text().split("      - name: " + name + "\n", 1)[1]
    return textwrap.dedent(yaml.split("        run: |\n", 1)[1].split("\n      - name:", 1)[0])


# Keep the actual jq checks and shell exit handling. File state survives
# command substitutions, so a second poll can return a different result.
STUBS = r"""
git() {
  echo "git $*" >> calls
  if [ "$1" = rev-parse ]; then echo abc123; fi
}
sleep() { touch waited; }
gh() {
  echo "gh $*" >> calls
  case "$*" in
    "api repos/CasaVargas/homebrew-tap --jq .full_name") echo CasaVargas/homebrew-tap ;;
    "api repos/CasaVargas/homebrew-tap --jq .default_branch") echo main ;;
    "api repos/CasaVargas/Nimbus/releases/tags/v1.10.2")
      echo "{\"draft\":false,\"prerelease\":false,\"assets\":[
        {\"name\":\"Nimbus-1.10.2.dmg.sha256\",\"id\":123},
        {\"name\":\"Nimbus-1.10.2.dmg\",\"digest\":\"sha256:$SHA\"}]}" ;;
    "api repos/CasaVargas/Nimbus/releases/assets/123 "*)
      echo "${checksum:-$SHA}  Nimbus-1.10.2.dmg" ;;
    "pr list "*)
      if [ -n "${graphql_error:-}" ]; then echo "$graphql_error" >&2; return 1; fi
      echo "${existing:-}" ;;
    "api --method GET repos/CasaVargas/homebrew-tap/pulls "*)
      if [ -n "${rest_error:-}" ]; then return 1; fi
      echo "${existing:-}" ;;
    "api --method POST repos/CasaVargas/homebrew-tap/pulls "*) echo 53 ;;
    *"/abc123/check-runs?"*)
      if [ "${delay:-}" = yes ] && [ ! -e waited ]; then
        echo '[{"check_runs":[]}]'
      else
        echo "[{\"check_runs\":[{\"name\":\"${check:-audit}\",\"app\":{\"slug\":\"github-actions\"},
          \"status\":\"completed\",\"conclusion\":\"${audit_result:-success}\"}]}]"
      fi ;;
    *"/abc123/status --jq "*) echo "${status:-success}" ;;
    "api repos/CasaVargas/homebrew-tap/pulls/53")
      echo "{\"state\":\"open\",\"draft\":false,\"head\":{\"ref\":\"bump-nimbus-1.10.2\",
        \"repo\":{\"full_name\":\"CasaVargas/homebrew-tap\"},\"sha\":\"${head:-abc123}\"},\"base\":{\"ref\":\"main\"}}" ;;
    "api --method PUT repos/CasaVargas/homebrew-tap/pulls/53/merge "*)
      echo "{\"merged\":${merged:-true}}" ;;
    *) echo "Unexpected gh command: $*" >&2; return 99 ;;
  esac
}
"""


class HomebrewBumpTests(unittest.TestCase):
    rate_limit = "GraphQL: API rate limit already exceeded for user ID 123."
    pull_step = "Open the PR, wait for the audit, merge"

    def run_step(self, name=pull_step, success=True, **options):
        with tempfile.TemporaryDirectory() as directory:
            env = dict(PATH=os.environ["PATH"], RUNNER_TEMP=directory, GITHUB_OUTPUT="output",
                       GITHUB_REPOSITORY="CasaVargas/Nimbus", TAP_TOKEN="fake", TAG="v1.10.2",
                       VERSION="1.10.2", SHA="a" * 64, **options)
            result = subprocess.run(["bash", "-c", STUBS + step(name)], cwd=directory,
                                    env=env, capture_output=True, text=True, timeout=10)
            calls = (Path(directory) / "calls").read_text()
            self.assertEqual(result.returncode == 0, success, result.stderr + result.stdout + calls)
            self.assertEqual("git push origin --delete" in calls, success and name == self.pull_step)
            return calls

    def test_release_uses_rest_and_checks_the_dmg_digest(self):
        calls = self.run_step("Resolve the release")
        self.assertIn("releases/assets/123", calls)
        self.run_step("Resolve the release", success=False, checksum="b" * 64)

    def test_normal_lookup_creates_once_and_waits_for_audit(self):
        calls = self.run_step(delay="yes")
        self.assertNotIn("--method GET", calls)
        self.assertEqual(calls.count("--method POST"), 1)
        self.assertEqual(calls.count("/check-runs"), 2)
        self.assertIn("merge_method=squash -f sha=abc123", calls)

    def test_graphql_limit_reuses_matching_pr_or_creates_once(self):
        for existing in ("53", ""):
            with self.subTest(existing=existing):
                calls = self.run_step(graphql_error=self.rate_limit, existing=existing)
                self.assertIn("-f state=open -f base=main -f head=CasaVargas:bump-nimbus-1.10.2", calls)
                self.assertEqual(calls.count("--method POST"), int(not existing))
                self.assertEqual(calls.count("--method PUT"), 1)

    def test_lookup_errors_never_create_a_pr(self):
        calls = self.run_step(success=False, graphql_error="GraphQL: Resource not accessible")
        self.assertNotIn("--method GET", calls)
        self.assertNotIn("--method POST", calls)
        calls = self.run_step(success=False, graphql_error=self.rate_limit, rest_error="yes")
        self.assertNotIn("--method POST", calls)

    def test_never_merge_without_a_green_audit_on_the_same_head(self):
        for case in (dict(audit_result="failure"), dict(audit_result="skipped"), dict(check="other"),
                     dict(head="moved"), dict(status="failure")):
            with self.subTest(case=case):
                calls = self.run_step(success=False, graphql_error=self.rate_limit, **case)
                self.assertNotIn("--method PUT", calls)

    def test_merge_refusal_keeps_the_branch(self):
        calls = self.run_step(success=False, merged="false")
        self.assertEqual(calls.count("--method PUT"), 1)
