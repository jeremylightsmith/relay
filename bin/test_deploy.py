#!/usr/bin/env python3
"""Tests for the RE408 deploy scripts in bin/: the Code flow's ship-to-main squash and the
helpers and deploy steps the Deploy flow runs.

The scripts are bash, so these tests drive them as subprocesses against throwaway git repos
(a bare `origin` plus a clone) and a stub `hamaca` CLI (`HAMACA=<stub>`). They need only `git`,
`bash` and `python3`, because `mix precommit` runs them on CI's ubuntu runner too.

Run: python3 bin/test_deploy.py
"""
import base64
import os
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
import unittest.mock
import xml.etree.ElementTree as ET

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(REPO_ROOT, "bin")

SHIP = os.path.join(BIN, "ship_to_main.sh")
TOUCHED = os.path.join(BIN, "card_touched_flutter.sh")

# The App Store listing lives here; deploy_ios.sh uploads it only when a card changed it.
LISTING_PATHSPECS = ("flutter/ios/fastlane/metadata", "flutter/ios/fastlane/screenshots")

TITLE = "let’s move Deploying off of CI"
TRAILER = "Co-Authored-By: Claude <noreply@anthropic.com>"
NOTHING_TO_SHIP = "ship_to_main: nothing to ship — origin/main..HEAD is empty"

# RE458: a card can target a branch other than main. The runner exports its target and ref to
# every node (precommit included), so the test process may inherit them from the card being built.
TARGET = "exp/flows"
TARGET_LIB = os.path.join(BIN, "target_lib.sh")


def git(cwd, *args):
    """Run git in `cwd` and return its stripped stdout; raise on failure."""
    return subprocess.run(
        ["git", *args], cwd=cwd, check=True, capture_output=True, text=True
    ).stdout.strip()


def _configure(repo):
    git(repo, "config", "user.name", "Test")
    git(repo, "config", "user.email", "test@example.com")
    git(repo, "config", "commit.gpgsign", "false")
    # No background auto-gc / maintenance: a detached gc racing TemporaryDirectory cleanup fails the test.
    git(repo, "config", "gc.auto", "0")
    git(repo, "config", "maintenance.auto", "false")


def make_repo(tmp):
    """A bare `origin` and a clone of it with one initial commit on `main`, pushed.

    Returns (work_dir, origin_dir)."""
    origin = os.path.join(tmp, "origin.git")
    work = os.path.join(tmp, "work")
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", origin], check=True)
    subprocess.run(["git", "clone", "-q", origin, work], check=True, capture_output=True)
    _configure(work)
    git(work, "checkout", "-q", "-B", "main")
    commit(work, {"README.md": "hello\n"}, "initial")
    git(work, "push", "-q", "origin", "main")
    return work, origin


def commit(work_dir, files, subject):
    """Write `files` ({relative path: content}) in `work_dir`, commit them, return the sha."""
    for rel, content in files.items():
        path = os.path.join(work_dir, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(content)
        git(work_dir, "add", "--", rel)
    git(work_dir, "commit", "-q", "-m", subject)
    return git(work_dir, "rev-parse", "HEAD")


def stub_bin(tmp, name, script_body):
    """Write an executable stub `tmp/stubs/<name>` and return its path."""
    stubs = os.path.join(tmp, "stubs")
    os.makedirs(stubs, exist_ok=True)
    path = os.path.join(stubs, name)
    with open(path, "w", encoding="utf-8") as f:
        f.write(script_body)
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return path


def deploy_env_names():
    """Every deploy variable the scripts read, scrubbed so the developer's own shell (e.g. a
    direnv-loaded .envrc.local) can't leak into a test."""
    return {"FLY_API_TOKEN", "FASTLANE_USER", "FASTLANE_PASSWORD", "BETA_GROUP",
            "TESTFLIGHT_EXTERNAL", *IOS_VARS, *ANDROID_VARS}


def target_env_names():
    """The card target and ref the runner exports to a node (RE458). The precommit gate of a card
    that targets another branch runs this suite with them set, so they are scrubbed too: a
    main-path test must see main unless it asks for a target."""
    return {"HAMACA_TARGET", "RELAY_TARGET", "HAMACA_REF", "RELAY_REF"}


def run_script(script, args, cwd, env_overrides=None):
    """Run a repo bin/ script by absolute path, stubs first on PATH, deploy secrets and the
    runner's card target/ref scrubbed (a test opts back in through `env_overrides`)."""
    scrubbed = deploy_env_names() | target_env_names()
    env = {k: v for k, v in os.environ.items() if k not in scrubbed}
    overrides = dict(env_overrides or {})
    stubs = overrides.pop("STUBS", None)
    if stubs:
        env["PATH"] = stubs + os.pathsep + env.get("PATH", "")
    env.update(overrides)
    return subprocess.run(
        [script, *args], cwd=cwd, env=env, capture_output=True, text=True
    )


RELAY_STUB = """#!/usr/bin/env bash
echo "$*" >> "{log}"
if [ "$1" = card ] && [ "$3" = --field ] && [ "$4" = title ]; then
  printf '%s\\n' "{title}"
fi
exit 0
"""


class ScriptCase(unittest.TestCase):
    """Shared fixture: a fresh origin + clone and a stub hamaca CLI that logs its argv."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = self._tmp.name
        self.work, self.origin = make_repo(self.tmp)
        self.relay_log = os.path.join(self.tmp, "relay.log")
        self.relay = stub_bin(
            self.tmp, "hamaca", RELAY_STUB.format(log=self.relay_log, title=TITLE)
        )

    def run_in_work(self, script, *args, **env):
        overrides = {"HAMACA": self.relay, "STUBS": os.path.dirname(self.relay)}
        overrides.update(env)
        return run_script(script, list(args), self.work, overrides)

    def push_target(self, files=None, subject="exp change"):
        """Branch `exp/flows` off the clone's HEAD, optionally commit `files` on it, push it to
        origin and fetch, so origin carries both main and the target. Leaves exp/flows checked out
        and returns its sha."""
        git(self.work, "checkout", "-q", "-b", TARGET)
        if files:
            commit(self.work, files, subject)
        git(self.work, "push", "-q", "origin", TARGET)
        git(self.work, "fetch", "-q", "origin")
        return git(self.work, "rev-parse", "HEAD")

    def remote_target(self):
        return git(self.origin, "rev-parse", TARGET)

    def relay_calls(self):
        if not os.path.exists(self.relay_log):
            return []
        with open(self.relay_log, encoding="utf-8") as f:
            return [line.rstrip("\n") for line in f]

    def comment_calls(self):
        return [c for c in self.relay_calls() if c.startswith("comment")]

    def remote_main(self):
        return git(self.origin, "rev-parse", "main")


ENV_PROBE = """#!/usr/bin/env bash
echo "HAMACA_TARGET=${HAMACA_TARGET-unset} RELAY_TARGET=${RELAY_TARGET-unset} \
HAMACA_REF=${HAMACA_REF-unset} RELAY_REF=${RELAY_REF-unset}"
"""


class RunScriptScrubbingTest(unittest.TestCase):
    """RE458 scenario 10: the runner exports the card's target and ref to the precommit gate, so
    this suite can inherit HAMACA_TARGET=<some branch>. run_script must hide them, or every
    main-path test fails whenever the card being built targets another branch."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.probe = stub_bin(self._tmp.name, "probe", ENV_PROBE)

    def test_the_runners_target_and_ref_do_not_reach_the_script(self):
        leaked = {"HAMACA_TARGET": "exp/x", "RELAY_TARGET": "exp/x",
                  "HAMACA_REF": "RE99", "RELAY_REF": "RE99"}
        with unittest.mock.patch.dict(os.environ, leaked):
            result = run_script(self.probe, [], self._tmp.name)
        self.assertEqual(
            result.stdout.strip(),
            "HAMACA_TARGET=unset RELAY_TARGET=unset HAMACA_REF=unset RELAY_REF=unset",
        )

    def test_a_test_can_still_set_the_target_explicitly(self):
        with unittest.mock.patch.dict(os.environ, {"HAMACA_TARGET": "exp/x"}):
            result = run_script(self.probe, [], self._tmp.name, {"HAMACA_TARGET": TARGET})
        self.assertIn(f"HAMACA_TARGET={TARGET} ", result.stdout)


TARGET_LIB_PROBE = """#!/usr/bin/env bash
set -euo pipefail
. "{lib}"
if target_is_deploy_branch; then deploy=yes; else deploy=no; fi
echo "DEPLOY_BRANCH=$DEPLOY_BRANCH TARGET=$TARGET deploy=$deploy"
"""


class TargetLibTest(unittest.TestCase):
    """bin/target_lib.sh is the ONE place this repo names its deploy/CI branch (main) and reads
    the card's target; every RE board script sources it under `set -euo pipefail`."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.probe = stub_bin(self._tmp.name, "probe", TARGET_LIB_PROBE.format(lib=TARGET_LIB))

    def probe_with(self, **env):
        result = run_script(self.probe, [], self._tmp.name, env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_no_target_means_main(self):
        self.assertEqual(self.probe_with(), "DEPLOY_BRANCH=main TARGET=main deploy=yes")

    def test_hamaca_target_wins(self):
        self.assertEqual(self.probe_with(HAMACA_TARGET=TARGET, RELAY_TARGET="other"),
                         f"DEPLOY_BRANCH=main TARGET={TARGET} deploy=no")

    def test_relay_target_is_the_fallback(self):
        self.assertEqual(self.probe_with(RELAY_TARGET=TARGET),
                         f"DEPLOY_BRANCH=main TARGET={TARGET} deploy=no")

    def test_main_as_an_explicit_target_is_the_deploy_branch(self):
        self.assertEqual(self.probe_with(HAMACA_TARGET="main"),
                         "DEPLOY_BRANCH=main TARGET=main deploy=yes")

    def test_deploy_branch_main_is_defined_only_in_target_lib(self):
        for name in sorted(os.listdir(BIN)):
            path = os.path.join(BIN, name)
            if name == "target_lib.sh" or not name.endswith(".sh"):
                continue
            with open(path, encoding="utf-8") as f:
                self.assertNotIn("DEPLOY_BRANCH=", f.read(), name)


class ShipToMainTest(ScriptCase):
    """RE408 drops PRs from the RE board's Code flow: `merge` squashes the card's branch into one
    `<REF> <title>` commit and pushes it fast-forward to main. It must never force and never
    re-fetch — if main moved since `resync`, the push has to be rejected so the flow loops back
    to rebase, instead of silently folding someone else's commits into this card's commit."""

    def branch_two_ahead(self):
        self.old_main = git(self.work, "rev-parse", "HEAD")
        git(self.work, "checkout", "-q", "-b", "card")
        commit(self.work, {"lib/x.ex": "one\n"}, "a1")
        commit(self.work, {"lib/x.ex": "two\n"}, "a2")
        self.branch_tree = git(self.work, "rev-parse", "HEAD^{tree}")

    def test_squashes_the_branch_into_one_ref_title_commit_on_main(self):
        self.branch_two_ahead()
        result = self.run_in_work(SHIP, "RE408")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

        self.assertEqual(
            git(self.origin, "log", "main", "-1", "--format=%s"), f"RE408 {TITLE}"
        )
        self.assertEqual(git(self.origin, "rev-parse", "main^"), self.old_main)
        self.assertEqual(git(self.origin, "rev-list", "--count", f"{self.old_main}..main"), "1")
        body = git(self.origin, "log", "main", "-1", "--format=%b")
        self.assertIn("* a1", body)
        self.assertIn("* a2", body)
        self.assertLess(body.index("* a1"), body.index("* a2"))
        self.assertIn(TRAILER, body)
        self.assertEqual(git(self.origin, "rev-parse", "main^{tree}"), self.branch_tree)

    def test_an_empty_commit_ships_so_main_gets_a_new_push(self):
        """A "retrigger CI" commit changes no file but is still something to ship."""
        old_main = self.remote_main()
        git(self.work, "checkout", "-q", "-b", "card")
        git(self.work, "commit", "-q", "--allow-empty", "-m", "retrigger CI")
        result = self.run_in_work(SHIP, "RE408")

        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(git(self.origin, "rev-parse", "main^"), old_main)
        self.assertEqual(
            git(self.origin, "log", "main", "-1", "--format=%s"), f"RE408 {TITLE}"
        )
        self.assertIn("* retrigger CI", git(self.origin, "log", "main", "-1", "--format=%b"))

    def test_comments_the_short_sha_on_the_card(self):
        self.branch_two_ahead()
        result = self.run_in_work(SHIP, "RE408")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

        short = git(self.work, "rev-parse", "--short", "origin/main")
        self.assertIn(f"comment RE408 Shipped to main as {short}", self.relay_calls())

    def test_nothing_ahead_of_origin_main_is_a_no_op(self):
        before = self.remote_main()
        head_before = git(self.work, "rev-parse", "HEAD")
        result = self.run_in_work(SHIP, "RE408")

        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(NOTHING_TO_SHIP, result.stdout + result.stderr)
        self.assertEqual(git(self.work, "rev-parse", "HEAD"), head_before)
        self.assertEqual(self.remote_main(), before)
        self.assertEqual(self.comment_calls(), [])

    def test_a_second_run_after_shipping_is_a_no_op(self):
        self.branch_two_ahead()
        first = self.run_in_work(SHIP, "RE408")
        self.assertEqual(first.returncode, 0, first.stderr + first.stdout)
        shipped = self.remote_main()

        second = self.run_in_work(SHIP, "RE408")
        self.assertEqual(second.returncode, 0, second.stderr + second.stdout)
        self.assertIn(NOTHING_TO_SHIP, second.stdout + second.stderr)
        self.assertEqual(self.remote_main(), shipped)

    def test_a_moved_main_rejects_the_push_without_forcing(self):
        git(self.work, "checkout", "-q", "-b", "card")
        commit(self.work, {"lib/x.ex": "card\n"}, "card change")

        other = os.path.join(self.tmp, "other")
        subprocess.run(["git", "clone", "-q", self.origin, other], check=True, capture_output=True)
        _configure(other)
        theirs = commit(other, {"lib/y.ex": "theirs\n"}, "someone else")
        git(other, "push", "-q", "origin", "main")

        result = self.run_in_work(SHIP, "RE408")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.remote_main(), theirs)
        self.assertEqual(self.comment_calls(), [])

    def test_an_empty_card_title_fails_before_squashing(self):
        self.branch_two_ahead()
        head_before = git(self.work, "rev-parse", "HEAD")
        stub_bin(self.tmp, "hamaca", RELAY_STUB.format(log=self.relay_log, title="  "))

        result = self.run_in_work(SHIP, "RE408")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("ship_to_main: card RE408 has no title", result.stderr)
        self.assertEqual(git(self.work, "rev-parse", "HEAD"), head_before)
        self.assertEqual(self.remote_main(), self.old_main)

    def test_a_failed_card_comment_after_the_push_still_exits_0(self):
        self.branch_two_ahead()
        stub_bin(
            self.tmp,
            "hamaca",
            RELAY_STUB.format(log=self.relay_log, title=TITLE).replace(
                "exit 0", '[ "$1" = comment ] && exit 7\nexit 0'
            ),
        )

        result = self.run_in_work(SHIP, "RE408")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        short = git(self.work, "rev-parse", "--short", "origin/main")
        self.assertIn(f"could not comment on RE408 (shipped as {short})", result.stderr)

    def test_no_argument_prints_usage(self):
        result = self.run_in_work(SHIP)
        self.assertNotEqual(result.returncode, 0)
        self.assertRegex(result.stdout + result.stderr, r"usage:.*bin/ship_to_main\.sh <REF>")

    def test_the_script_never_forces_or_fetches(self):
        with open(SHIP, encoding="utf-8") as f:
            text = f.read()
        for banned in ("--force", "--force-with-lease", "git fetch", "git-fetch"):
            self.assertNotIn(banned, text)
        self.assertIsNone(re.search(r"push[^\n]*\s\+", text), "push with a + refspec")

    def test_the_default_cli_is_hamaca(self):
        with open(SHIP, encoding="utf-8") as f:
            self.assertIn('"${HAMACA:-./hamaca}"', f.read())

    # RE458: a card targeting another branch ships there, never to main.

    def test_a_non_main_target_gets_the_squashed_commit_and_main_is_untouched(self):
        main_before = self.remote_main()
        target_before = self.push_target({"lib/exp.ex": "exp\n"})
        git(self.work, "checkout", "-q", "-b", "card")
        commit(self.work, {"lib/x.ex": "one\n"}, "a1")
        commit(self.work, {"lib/x.ex": "two\n"}, "a2")

        result = self.run_in_work(SHIP, "RE7", HAMACA_TARGET=TARGET)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

        self.assertEqual(git(self.origin, "log", TARGET, "-1", "--format=%s"), f"RE7 {TITLE}")
        self.assertEqual(git(self.origin, "rev-parse", f"{TARGET}^"), target_before)
        self.assertEqual(git(self.origin, "rev-list", "--count", f"{target_before}..{TARGET}"), "1")
        self.assertEqual(self.remote_main(), main_before)
        short = git(self.work, "rev-parse", "--short", "HEAD")
        self.assertEqual(self.comment_calls(), [f"comment RE7 Shipped to {TARGET} as {short}"])
        self.assertIn(f"ship_to_main: pushing {short} to {TARGET}", result.stderr)

    def test_nothing_ahead_of_a_non_main_target_is_a_no_op(self):
        self.push_target({"lib/exp.ex": "exp\n"})
        result = self.run_in_work(SHIP, "RE7", HAMACA_TARGET=TARGET)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(
            f"ship_to_main: nothing to ship — origin/{TARGET}..HEAD is empty", result.stderr
        )
        self.assertEqual(self.comment_calls(), [])

    def test_a_moved_non_main_target_rejects_the_push(self):
        self.push_target()
        git(self.work, "checkout", "-q", "-b", "card")
        commit(self.work, {"lib/x.ex": "card\n"}, "card change")

        other = os.path.join(self.tmp, "other")
        subprocess.run(["git", "clone", "-q", "-b", TARGET, self.origin, other],
                       check=True, capture_output=True)
        _configure(other)
        theirs = commit(other, {"lib/y.ex": "theirs\n"}, "someone else")
        git(other, "push", "-q", "origin", TARGET)

        result = self.run_in_work(SHIP, "RE7", HAMACA_TARGET=TARGET)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.remote_target(), theirs)
        self.assertEqual(self.comment_calls(), [])


class CardTouchedFlutterTest(ScriptCase):
    """The Deploy flow ships to TestFlight / Play only when the card's own commit on main touched
    flutter/. The card's commit is found by its `<REF> ` subject prefix — the trailing space keeps
    RE40 from matching RE408 — and only the newest such commit counts."""

    def push_main(self):
        git(self.work, "push", "-q", "origin", "main")
        git(self.work, "fetch", "-q", "origin")

    def test_newest_card_commit_touching_flutter_exits_0(self):
        commit(self.work, {"flutter/lib/main.dart": "void main() {}\n"}, "RE408 flutter thing")
        self.push_main()
        result = self.run_in_work(TOUCHED, "RE408")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

    def test_only_the_newest_card_commit_counts(self):
        commit(self.work, {"flutter/pubspec.yaml": "name: x\n"}, "RE408 older flutter")
        commit(self.work, {"lib/relay.ex": "defmodule Relay do end\n"}, "RE408 newer elixir")
        self.push_main()
        result = self.run_in_work(TOUCHED, "RE408")
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)

    def test_no_card_commit_exits_1_with_a_log_line(self):
        result = self.run_in_work(TOUCHED, "RE999")
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)
        self.assertIn(
            "card_touched_flutter: no commit for RE999 on origin/main — "
            "treating as no flutter/ change",
            result.stdout + result.stderr,
        )

    def test_prefix_match_needs_the_trailing_space(self):
        commit(self.work, {"flutter/lib/main.dart": "x\n"}, "RE4080 thing")
        self.push_main()
        result = self.run_in_work(TOUCHED, "RE408")
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)

    def test_a_commit_with_thousands_of_flutter_paths_exits_0(self):
        # Enough paths to overflow a pipe buffer: a `git diff | grep -q` under pipefail would
        # SIGPIPE git diff and read as "did not touch flutter/".
        for i in range(3000):
            path = os.path.join(self.work, "flutter", "assets", f"f{i:04d}.txt")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as f:
                f.write(f"{i}\n")
        git(self.work, "add", "flutter")
        git(self.work, "commit", "-q", "-m", "RE408 regenerate assets")
        self.push_main()
        result = self.run_in_work(TOUCHED, "RE408")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

    def test_a_ref_in_a_body_line_is_not_a_card_commit(self):
        commit(self.work, {"flutter/lib/main.dart": "x\n"}, "RE408 flutter thing")
        commit(
            self.work,
            {"lib/relay.ex": "defmodule Relay do end\n"},
            "RE500 other card\n\nRE408 is mentioned here",
        )
        self.push_main()
        result = self.run_in_work(TOUCHED, "RE408")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

    def test_a_card_changing_a_listing_file_matches_the_listing_pathspecs(self):
        commit(self.work, {"flutter/ios/fastlane/metadata/en-US/name.txt": "Hamaca\n"},
               "RE408 listing")
        self.push_main()
        result = self.run_in_work(TOUCHED, "RE408", *LISTING_PATHSPECS)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

    def test_a_card_changing_only_dart_does_not_match_the_listing_pathspecs(self):
        commit(self.work, {"flutter/lib/a.dart": "void a() {}\n"}, "RE408 dart")
        self.push_main()
        result = self.run_in_work(TOUCHED, "RE408", *LISTING_PATHSPECS)
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)
        self.assertIn(" did not touch " + " ".join(LISTING_PATHSPECS), result.stderr)

    def test_no_pathspec_still_means_flutter(self):
        commit(self.work, {"flutter/lib/a.dart": "void a() {}\n"}, "RE408 dart")
        self.push_main()
        result = self.run_in_work(TOUCHED, "RE408")
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertRegex(result.stderr, r"card_touched_flutter: RE408 \(\w+\) touched flutter/\n")

    def test_no_argument_exits_2_with_usage(self):
        result = self.run_in_work(TOUCHED)
        self.assertEqual(result.returncode, 2)
        self.assertIn("usage:", result.stdout + result.stderr)

    def test_a_card_commit_on_the_target_branch_counts(self):
        self.push_target({"flutter/lib/main.dart": "void main() {}\n"}, "RE7 flutter thing")
        result = self.run_in_work(TOUCHED, "RE7", HAMACA_TARGET=TARGET)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

    def test_a_card_commit_only_on_the_target_branch_is_not_on_main(self):
        self.push_target({"flutter/lib/main.dart": "void main() {}\n"}, "RE7 flutter thing")
        result = self.run_in_work(TOUCHED, "RE7")
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)
        self.assertIn("no commit for RE7 on origin/main", result.stderr)



# ── Deploy scripts (the Deploy flow's nodes) ──────────────────────────────────────────────

AWAIT_MAIN_CI = os.path.join(BIN, "await_main_ci.sh")
DEPLOY_FLY = os.path.join(BIN, "deploy_fly.sh")
DEPLOY_IOS = os.path.join(BIN, "deploy_ios.sh")
DEPLOY_ANDROID = os.path.join(BIN, "deploy_android.sh")
FLUTTER_VALIDATE = os.path.join(BIN, "flutter_validate.sh")
FLUTTER_GATE = os.path.join(BIN, "flutter_gate.sh")
IOS_FASTFILE = os.path.join(REPO_ROOT, "flutter", "ios", "fastlane", "Fastfile")
ANDROID_FASTFILE = os.path.join(REPO_ROOT, "flutter", "android", "fastlane", "Fastfile")

SECRETS_HINT = "export them in the runner's environment (e.g. .envrc.local), then restart it"
FLY_FAIL = f"deploy_fly: missing required variables: FLY_API_TOKEN — {SECRETS_HINT}"
IOS_SKIP = "deploy_ios: no flutter/ changes for RE408 — skipping iOS"
ANDROID_SKIP = "deploy_android: no flutter/ changes for RE408 — skipping Android"
ANDROID_NO_CREDS = "deploy_android: Android credentials not configured — skipping Play deploy (RLY-103)"
ANDROID_NO_GOOGLE = f"deploy_android: missing required variables: GOOGLE_SERVER_CLIENT_ID — {SECRETS_HINT}"

PEM = "-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----"
VALIDATION = [
    "flutter pub get",
    "flutter analyze",
    "dart format --output=none --set-exit-if-changed .",
    "flutter test",
]

# Every tool stub appends one line per call to the shared log, then does its tool's extra bit.
TOOL_STUB = """#!/usr/bin/env bash
kf=0
if [ -n "${{FASTLANE_API_KEY_PATH:-}}" ] && [ -f "$FASTLANE_API_KEY_PATH" ]; then kf=1; fi
echo "$(basename "$0") $* | cwd=$PWD BUILD_NUMBER=${{BUILD_NUMBER:-}} APP_VERSION=${{APP_VERSION:-}} keyfile_exists=$kf" >> "{log}"
{extra}
exit 0
"""

# flutter: STUB_FLUTTER_FAIL=<subcommand> makes that subcommand exit 1.
FLUTTER_EXTRA = '[ "${STUB_FLUTTER_FAIL:-}" = "$1" ] && exit 1'

# flyctl: STUB_FLYCTL_EXIT overrides the exit code.
FLYCTL_EXTRA = 'exit "${STUB_FLYCTL_EXIT:-0}"'

# fastlane: the build-number lanes write STUB_BUILD_NUMBER; `deploy` captures the secret files
# it can see into {cap}/ so the test can inspect them after the script cleaned up.
FASTLANE_EXTRA = """
case "$*" in
  *next_build_number) printf '%s\\n' "${{STUB_BUILD_NUMBER:-1}}" > "$RELAY_BUILD_NUMBER_FILE" ;;
  deploy)
    # Like the real build: increment_build_number and the README regeneration rewrite these.
    for f in Runner.xcodeproj/project.pbxproj Runner/Info.plist fastlane/README.md; do
      [ -f "$f" ] && echo stamped >> "$f"
    done
    if [ -n "${{FASTLANE_API_KEY_PATH:-}}" ]; then
      echo "$FASTLANE_API_KEY_PATH" > "{cap}/keypath"
      [ -f "$FASTLANE_API_KEY_PATH" ] && cp "$FASTLANE_API_KEY_PATH" "{cap}/key.p8"
    fi
    if [ -f key.properties ]; then
      cp key.properties "{cap}/key.properties"
      sf=$(sed -n 's/^storeFile=//p' key.properties)
      echo "$sf" > "{cap}/storefile"
      [ -f "$sf" ] && cp "$sf" "{cap}/keystore"
    fi
    if [ -n "${{PLAY_STORE_CONFIG_JSON_PATH:-}}" ]; then
      echo "$PLAY_STORE_CONFIG_JSON_PATH" > "{cap}/playpath"
      [ -f "$PLAY_STORE_CONFIG_JSON_PATH" ] && echo yes > "{cap}/play_exists"
    fi
    ;;
esac
"""

# relay: `version --field sha` prints line N of {seq} on its Nth call (the last line after).
RELAY_VERSION_STUB = """#!/usr/bin/env bash
echo "$*" >> "{log}"
if [ "$1" = version ]; then
  n=$(grep -c '^version' "{log}")
  total=$(wc -l < "{seq}")
  [ "$n" -gt "$total" ] && n=$total
  sed -n "${{n}}p" "{seq}"
fi
exit 0
"""

IOS_VARS = {
    "APP_STORE_CONNECT_PRIVATE_KEY": base64.b64encode(PEM.encode()).decode(),
    "APP_STORE_CONNECT_KEY_ID": "KEY123",
    "APP_STORE_CONNECT_ISSUER_ID": "issuer-1",
    "MATCH_PASSWORD": "matchpw",
    "MATCH_GIT_BASIC_AUTHORIZATION": "basic-auth",
    "RELAY_BASE_URL": "https://relay.example.com",
    "GOOGLE_IOS_CLIENT_ID": "ios-client",
    "GOOGLE_SERVER_CLIENT_ID": "server-client",
}

ANDROID_VARS = {
    "ANDROID_KEYSTORE_BASE64": base64.b64encode(b"KS").decode(),
    "ANDROID_KEYSTORE_PASSWORD": "storepw",
    "ANDROID_KEY_PASSWORD": "keypw",
    "ANDROID_KEY_ALIAS": "upload",
    "PLAY_STORE_CONFIG_JSON_BASE64": base64.b64encode(b'{"type":"service_account"}').decode(),
    "GOOGLE_SERVER_CLIENT_ID": "server-client",
}


# gh: `run list` prints line N of {seq} on its Nth call (the last line after; "-" = no run yet),
# `run view` prints {jobs}, and every call is logged.
GH_STUB = """#!/usr/bin/env bash
echo "gh $*" >> "{log}"
case "$1 $2" in
  "run list")
    n=$(grep -c '^gh run list' "{log}")
    total=$(wc -l < "{seq}")
    [ "$n" -gt "$total" ] && n=$total
    sed -n "${{n}}p" "{seq}" | sed 's/^-$//'
    ;;
  "run view") cat "{jobs}" ;;
esac
exit 0
"""

RUN_URL = "https://github.com/o/r/actions/runs/7"


def run_row(status, conclusion="none", attempt=1):
    return "\t".join(["7", status, conclusion, str(attempt), RUN_URL])


class AwaitMainCiTest(ScriptCase):
    """await_main_ci.sh holds the Code flow until main's CI has passed on the commit it just
    shipped: it waits for the run to appear and finish, re-runs failed jobs once (flakes), and
    fails naming the failing jobs, so the ci-fixer has something to go on."""

    def setUp(self):
        super().setUp()
        self.gh_log = os.path.join(self.tmp, "gh.log")
        self.seq = os.path.join(self.tmp, "runs")
        jobs = os.path.join(self.tmp, "jobs")
        with open(jobs, "w", encoding="utf-8") as f:
            f.write("Browser journeys (Playwright)\n")
        stub_bin(self.tmp, "gh", GH_STUB.format(log=self.gh_log, seq=self.seq, jobs=jobs))
        self.head = git(self.work, "rev-parse", "HEAD")

    def runs(self, *rows):
        with open(self.seq, "w", encoding="utf-8") as f:
            f.write("".join(r + "\n" for r in rows))

    def await_ci(self, *args, **env):
        overrides = {"STUBS": os.path.dirname(self.relay), "AWAIT_POLL_SECONDS": "0"}
        overrides.update(env)
        return run_script(AWAIT_MAIN_CI, list(args), self.work, overrides)

    def gh_calls(self, prefix):
        with open(self.gh_log, encoding="utf-8") as f:
            return [line.rstrip("\n") for line in f if line.startswith(prefix)]

    def test_a_green_run_for_head_succeeds(self):
        self.runs(run_row("completed", "success"))
        result = self.await_ci()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"await_main_ci: main CI passed for {self.head}: {RUN_URL}", result.stderr)
        self.assertIn(f"--commit {self.head}", self.gh_calls("gh run list")[0])
        self.assertIn("--branch main --event push", self.gh_calls("gh run list")[0])

    def test_an_explicit_sha_is_the_commit_awaited(self):
        self.runs(run_row("completed", "success"))
        self.await_ci("abc1234")
        self.assertIn("--commit abc1234", self.gh_calls("gh run list")[0])

    def test_waits_for_the_run_to_appear_and_finish(self):
        self.runs("-", run_row("in_progress"), run_row("completed", "success"))
        result = self.await_ci()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.gh_calls("gh run list")), 3)

    def test_a_first_failure_re_runs_the_failed_jobs_once(self):
        self.runs(run_row("completed", "failure"), run_row("queued", attempt=2),
                  run_row("completed", "success", attempt=2))
        result = self.await_ci()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.gh_calls("gh run rerun"), ["gh run rerun 7 --failed"])

    def test_a_failure_after_the_re_run_fails_naming_the_jobs(self):
        self.runs(run_row("completed", "failure", attempt=2))
        result = self.await_ci()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(
            f"await_main_ci: FAILED: main CI failed again for {self.head} after a re-run "
            f"(Browser journeys (Playwright)): {RUN_URL}",
            result.stderr,
        )
        self.assertEqual(self.gh_calls("gh run rerun"), [])

    def test_a_cancelled_run_fails(self):
        self.runs(run_row("completed", "cancelled"))
        result = self.await_ci()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f"await_main_ci: FAILED: main CI run for {self.head} was cancelled: {RUN_URL}",
                      result.stderr)

    def test_a_non_main_target_skips_without_asking_github(self):
        self.runs(run_row("completed", "success"))
        result = self.await_ci(HAMACA_TARGET=TARGET)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            f"await_main_ci: skipped — {TARGET} is not main; CI only runs on main", result.stderr
        )
        self.assertFalse(os.path.exists(self.gh_log) and os.path.getsize(self.gh_log) > 0)

    def test_main_as_an_explicit_target_still_waits_for_main_ci(self):
        self.runs(run_row("completed", "success"))
        result = self.await_ci(HAMACA_TARGET="main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"await_main_ci: main CI passed for {self.head}: {RUN_URL}", result.stderr)
        self.assertIn("--branch main --event push", self.gh_calls("gh run list")[0])

    def test_gives_up_after_the_timeout(self):
        self.runs(run_row("in_progress"))
        result = self.await_ci(AWAIT_TIMEOUT_SECONDS="0")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f"await_main_ci: FAILED: timed out waiting: main CI run 7 for {self.head}",
                      result.stderr)


class DeployCase(ScriptCase):
    """A clone holding a Flutter app skeleton, with logging stubs for every external tool."""

    def setUp(self):
        super().setUp()
        commit(
            self.work,
            {
                "flutter/pubspec.yaml": "name: relay\nversion: 1.2.3+7\n",
                "flutter/ios/.keep": "",
                "flutter/android/.keep": "",
            },
            "flutter skeleton",
        )
        git(self.work, "push", "-q", "origin", "main")
        self.log = os.path.join(self.tmp, "tools.log")
        self.cap = os.path.join(self.tmp, "captured")
        os.makedirs(self.cap)
        stub_bin(self.tmp, "flutter", TOOL_STUB.format(log=self.log, extra=FLUTTER_EXTRA))
        stub_bin(self.tmp, "dart", TOOL_STUB.format(log=self.log, extra=""))
        stub_bin(self.tmp, "flyctl", TOOL_STUB.format(log=self.log, extra=FLYCTL_EXTRA))
        stub_bin(
            self.tmp,
            "fastlane",
            TOOL_STUB.format(log=self.log, extra=FASTLANE_EXTRA.format(cap=self.cap)),
        )
        self.stubs = os.path.dirname(self.relay)
        self.head = git(self.work, "rev-parse", "HEAD")
        # The scripts' mktemp files land here, so a test can prove none outlived the script.
        self.scratch = os.path.join(self.tmp, "scratch")
        os.makedirs(self.scratch)

    def ship_card(self, flutter=True, files=None):
        """Push a `RE408 …` card commit: a flutter/lib or lib/ file, or exactly `files`."""
        if files is None:
            files = {"flutter/lib/a.dart": "void a() {}\n"} if flutter else {"lib/a.ex": "a\n"}
        commit(self.work, files, "RE408 the card")
        git(self.work, "push", "-q", "origin", "main")
        git(self.work, "fetch", "-q", "origin")
        self.head = git(self.work, "rev-parse", "HEAD")

    def run_deploy(self, script, args=(), env=None):
        overrides = {"HAMACA": self.relay, "STUBS": self.stubs, "TMPDIR": self.scratch}
        overrides.update(env or {})
        return run_script(script, list(args), self.work, overrides)

    def tool_lines(self):
        if not os.path.exists(self.log):
            return []
        with open(self.log, encoding="utf-8") as f:
            return [line.rstrip("\n") for line in f]

    def commands(self):
        """Just the `<tool> <argv>` part of each log line."""
        return [line.split(" | ")[0] for line in self.tool_lines()]

    def line_for(self, command):
        return next(line for line in self.tool_lines() if line.split(" | ")[0] == command)

    def captured(self, name):
        path = os.path.join(self.cap, name)
        if not os.path.exists(path):
            return None
        with open(path, encoding="utf-8") as f:
            return f.read()

    def assert_cwd(self, command, suffix):
        self.assertRegex(self.line_for(command), r"cwd=\S*/work" + re.escape(suffix) + " ")


class DeployFlyTest(DeployCase):
    """deploy_fly.sh reproduces CI's `flyctl deploy` and only reports success once the board's
    /api/version serves HEAD — a deploy that never goes live must fail, not hang. It is
    idempotent: deploying Relay restarts the board, whose boot resume re-runs this node, so a
    HEAD that is already live must succeed without deploying again (else it loops forever)."""

    def relay_versions(self, *shas):
        seq = os.path.join(self.tmp, "versions")
        with open(seq, "w", encoding="utf-8") as f:
            f.write("".join(s + "\n" for s in shas))
        stub_bin(self.tmp, "hamaca", RELAY_VERSION_STUB.format(log=self.relay_log, seq=seq))

    def version_calls(self):
        return [c for c in self.relay_calls() if c.startswith("version")]

    def test_the_default_cli_is_hamaca(self):
        with open(DEPLOY_FLY, encoding="utf-8") as f:
            self.assertIn('"${HAMACA:-./hamaca}"', f.read())

    def test_no_fly_token_fails_without_calling_flyctl(self):
        result = self.run_deploy(DEPLOY_FLY)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(FLY_FAIL, result.stderr)
        self.assertEqual(self.commands(), [])

    def test_a_head_that_is_already_live_succeeds_without_deploying(self):
        self.relay_versions(self.head)
        result = self.run_deploy(DEPLOY_FLY, env={"FLY_API_TOKEN": "x"})
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(self.commands(), [])
        self.assertIn(f"deploy_fly: {self.head} is already live — skipping the deploy", result.stdout)
        self.assertEqual(self.version_calls(), ["version --field sha"])

    def test_deploys_head_and_waits_until_it_is_live(self):
        self.relay_versions("0000000", self.head)
        result = self.run_deploy(DEPLOY_FLY, env={"FLY_API_TOKEN": "x"})
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

        built_at = git(self.work, "log", "-1", "--format=%cI", "HEAD")
        self.assertEqual(
            self.commands(),
            [
                f"flyctl deploy --remote-only --build-arg GIT_SHA={self.head} "
                f"--build-arg BUILT_AT={built_at}"
            ],
        )
        self.assertTrue(
            result.stdout.rstrip("\n").endswith(f"deploy_fly: live at {self.head}"),
            result.stdout,
        )
        self.assertEqual(self.version_calls(), ["version --field sha"] * 2)

    def test_polls_until_the_live_sha_is_head(self):
        self.relay_versions("0000000", "0000000", self.head)
        result = self.run_deploy(
            DEPLOY_FLY, env={"FLY_API_TOKEN": "x", "DEPLOY_POLL_SECONDS": "0"}
        )
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(len(self.version_calls()), 3)

    def test_gives_up_after_the_timeout(self):
        self.relay_versions("deadbeef")
        result = self.run_deploy(
            DEPLOY_FLY,
            env={"FLY_API_TOKEN": "x", "DEPLOY_POLL_SECONDS": "1", "DEPLOY_TIMEOUT_SECONDS": "2"},
        )
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(
            f"deploy_fly: live version is deadbeef, expected {self.head} — gave up after 2s",
            result.stderr,
        )

    def test_a_failed_flyctl_deploy_never_polls(self):
        self.relay_versions("0000000")
        result = self.run_deploy(
            DEPLOY_FLY, env={"FLY_API_TOKEN": "x", "STUB_FLYCTL_EXIT": "3"}
        )
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.version_calls(), ["version --field sha"])  # the pre-check only

    # RE458: only a card targeting main is deployed.

    def test_a_non_main_target_is_not_deployed_and_needs_no_token(self):
        result = self.run_deploy(DEPLOY_FLY, ["RE7"], {"HAMACA_TARGET": TARGET})
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(self.comment_calls(), [f"comment RE7 Not deployed: RE7 targets {TARGET}"])
        self.assertEqual(self.commands(), [])

    def test_a_non_main_target_without_a_ref_fails_with_usage(self):
        result = self.run_deploy(DEPLOY_FLY, [], {"HAMACA_TARGET": TARGET})
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("usage: bin/deploy_fly.sh", result.stderr)
        self.assertEqual(self.commands(), [])
        self.assertEqual(self.comment_calls(), [])

    def test_main_as_the_target_deploys_with_a_ref(self):
        for env in ({"HAMACA_TARGET": "main"}, {}):
            with self.subTest(env=env):
                open(self.relay_log, "w").close()
                open(self.log, "w").close()
                self.relay_versions("0000000", self.head)
                result = self.run_deploy(DEPLOY_FLY, ["RE7"], dict(env, FLY_API_TOKEN="x"))
                self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
                self.assertEqual(len(self.commands()), 1)
                self.assertTrue(self.commands()[0].startswith("flyctl deploy --remote-only"))
                self.assertFalse(any("Not deployed" in c for c in self.relay_calls()))
                self.assertIn(f"deploy_fly: live at {self.head}", result.stdout)


class DeployIosTest(DeployCase):
    """deploy_ios.sh: skip web-only cards before looking at secrets, fail fast naming every
    missing secret, then validate → build number → TestFlight upload → external distribution,
    removing the .p8 on every exit path."""

    def run_ios(self, **env):
        return self.run_deploy(DEPLOY_IOS, ["RE408"], env)

    def full_env(self, **changes):
        env = dict(IOS_VARS, STUB_BUILD_NUMBER="42")
        env.update(changes)
        return env

    def test_a_card_without_flutter_changes_skips_before_the_secret_check(self):
        self.ship_card(flutter=False)
        result = self.run_ios()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(IOS_SKIP, result.stdout)
        self.assertEqual(self.commands(), [])

    def test_head_ships_the_checkout_without_a_card_check(self):
        self.ship_card(flutter=False)
        result = self.run_deploy(DEPLOY_IOS, ["--head"], self.full_env())
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertNotIn("skipping iOS", result.stdout)
        self.assertIn("fastlane deploy", self.commands())
        self.assertIn("deploy_ios: shipped HEAD to TestFlight as 1.2.3 (42)", result.stdout)

    def test_files_the_build_stamps_are_restored(self):
        stamped = {
            "flutter/ios/Runner.xcodeproj/project.pbxproj": "pbxproj\n",
            "flutter/ios/Runner/Info.plist": "plist\n",
            "flutter/ios/fastlane/README.md": "readme\n",
        }
        commit(self.work, stamped, "ios project")
        self.ship_card(flutter=True)
        result = self.run_ios(**self.full_env())
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(git(self.work, "status", "--porcelain"), "")
        self.assertEqual(os.listdir(self.scratch), [])

    def test_missing_and_empty_variables_are_all_named(self):
        self.ship_card(flutter=True)
        env = dict(IOS_VARS, MATCH_PASSWORD="")
        del env["APP_STORE_CONNECT_KEY_ID"]
        result = self.run_ios(**env)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(
            "deploy_ios: missing required variables: APP_STORE_CONNECT_KEY_ID MATCH_PASSWORD — "
            f"{SECRETS_HINT}",
            result.stderr,
        )
        self.assertEqual(self.commands(), [])

    def test_validates_numbers_uploads_and_distributes_in_order(self):
        self.ship_card(flutter=True)
        result = self.run_ios(**self.full_env())
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

        self.assertEqual(
            self.commands(),
            VALIDATION
            + [
                "fastlane ios next_build_number",
                "fastlane deploy",
                "fastlane ios distribute_external",
            ],
        )
        for command in VALIDATION:
            self.assert_cwd(command, "/flutter")
        self.assert_cwd("fastlane ios next_build_number", "/flutter/ios")
        self.assert_cwd("fastlane deploy", "/flutter/ios")
        self.assertIn("BUILD_NUMBER=42 ", self.line_for("fastlane deploy"))
        self.assertIn("keyfile_exists=1", self.line_for("fastlane deploy"))
        self.assertIn(
            "BUILD_NUMBER=42 APP_VERSION=1.2.3 ", self.line_for("fastlane ios distribute_external")
        )
        self.assertTrue(self.captured("key.p8").startswith("-----BEGIN PRIVATE KEY-----"))
        self.assertFalse(os.path.exists(self.captured("keypath").strip()))
        self.assertEqual(os.listdir(self.scratch), [])

    def test_a_raw_pem_private_key_is_written_as_is(self):
        self.ship_card(flutter=True)
        result = self.run_ios(**self.full_env(APP_STORE_CONNECT_PRIVATE_KEY=PEM))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertTrue(self.captured("key.p8").startswith("-----BEGIN PRIVATE KEY-----"))

    def test_testflight_external_false_skips_distribution(self):
        self.ship_card(flutter=True)
        result = self.run_ios(**self.full_env(TESTFLIGHT_EXTERNAL="false"))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn("fastlane deploy", self.commands())
        self.assertFalse(any("distribute_external" in c for c in self.commands()))

    def test_a_failed_validation_stops_before_fastlane_and_removes_the_key(self):
        self.ship_card(flutter=True)
        result = self.run_ios(**self.full_env(STUB_FLUTTER_FAIL="test"))
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(any(c.startswith("fastlane") for c in self.commands()))
        self.assertEqual(os.listdir(self.scratch), [])

    LISTING_UPLOAD = "deploy_ios: uploading the App Store listing (metadata + screenshots)"
    LISTING_SKIP = "deploy_ios: listing unchanged for RE408 — skipping the App Store listing"

    def test_a_card_changing_the_listing_uploads_it_after_testflight(self):
        self.ship_card(files={"flutter/ios/fastlane/metadata/en-US/description.txt": "Hi\n"})
        result = self.run_ios(**self.full_env())
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(
            self.commands(),
            VALIDATION
            + [
                "fastlane ios next_build_number",
                "fastlane deploy",
                "fastlane ios distribute_external",
                "fastlane ios upload_listing",
            ],
        )
        self.assert_cwd("fastlane ios upload_listing", "/flutter/ios")
        self.assertIn("APP_VERSION=1.2.3 ", self.line_for("fastlane ios upload_listing"))
        self.assertIn("keyfile_exists=1", self.line_for("fastlane ios upload_listing"))
        self.assertIn(self.LISTING_UPLOAD, result.stdout)

    def test_a_card_not_changing_the_listing_skips_it(self):
        self.ship_card(flutter=True)
        result = self.run_ios(**self.full_env())
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertFalse(any("upload_listing" in c for c in self.commands()))
        self.assertIn(self.LISTING_SKIP, result.stdout)

    def test_the_listing_uploads_without_external_distribution(self):
        self.ship_card(files={"flutter/ios/fastlane/screenshots/en-US/01_needs_you.png": "png\n"})
        result = self.run_ios(**self.full_env(TESTFLIGHT_EXTERNAL="false"))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        commands = self.commands()
        self.assertFalse(any("distribute_external" in c for c in commands))
        self.assertIn("fastlane ios upload_listing", commands)
        self.assertLess(commands.index("fastlane deploy"),
                        commands.index("fastlane ios upload_listing"))

    def test_a_non_main_target_skips_ios_before_any_check(self):
        self.push_target({"flutter/lib/a.dart": "void a() {}\n"}, "RE7 the card")
        result = self.run_deploy(DEPLOY_IOS, ["RE7"], {"HAMACA_TARGET": TARGET})
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(f"deploy_ios: skipped — RE7 targets {TARGET}, not main",
                      result.stdout + result.stderr)
        self.assertEqual(self.comment_calls(), [])
        self.assertEqual(self.commands(), [])

    def test_head_ships_the_checkout_whatever_the_target(self):
        result = self.run_deploy(DEPLOY_IOS, ["--head"], self.full_env(HAMACA_TARGET=TARGET))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn("fastlane deploy", self.commands())

    def test_head_uploads_the_listing_last(self):
        self.ship_card(flutter=False)
        result = self.run_deploy(DEPLOY_IOS, ["--head"], self.full_env())
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(self.commands()[-1], "fastlane ios upload_listing")
        self.assertIn(self.LISTING_UPLOAD, result.stdout)


class DeployAndroidTest(DeployCase):
    """deploy_android.sh: skip web-only cards, skip cleanly (exit 0) until the RLY-103
    credentials exist, otherwise validate → build number → Play internal upload, removing the
    keystore, key.properties and Play JSON on exit."""

    def run_android(self, **env):
        return self.run_deploy(DEPLOY_ANDROID, ["RE408"], env)

    def test_a_card_without_flutter_changes_skips(self):
        self.ship_card(flutter=False)
        result = self.run_android()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(ANDROID_SKIP, result.stdout)
        self.assertEqual(self.commands(), [])

    def test_head_ships_the_checkout_without_a_card_check(self):
        self.ship_card(flutter=False)
        result = self.run_deploy(DEPLOY_ANDROID, ["--head"], dict(ANDROID_VARS, STUB_BUILD_NUMBER="17"))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertNotIn("skipping Android", result.stdout)
        self.assertIn("fastlane deploy", self.commands())
        self.assertIn("deploy_android: shipped HEAD to Google Play internal testing as build 17", result.stdout)

    def test_an_empty_credential_skips_the_play_deploy(self):
        self.ship_card(flutter=True)
        result = self.run_android(**dict(ANDROID_VARS, ANDROID_KEYSTORE_BASE64=""))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(ANDROID_NO_CREDS, result.stdout.splitlines())
        self.assertEqual(self.commands(), [])

    def test_a_non_main_target_skips_android_before_any_check(self):
        self.push_target({"flutter/lib/a.dart": "void a() {}\n"}, "RE7 the card")
        result = self.run_deploy(DEPLOY_ANDROID, ["RE7"], dict(ANDROID_VARS, HAMACA_TARGET=TARGET))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(f"deploy_android: skipped — RE7 targets {TARGET}, not main",
                      result.stdout + result.stderr)
        self.assertEqual(self.comment_calls(), [])
        self.assertEqual(self.commands(), [])

    def test_head_ships_the_checkout_whatever_the_target(self):
        result = self.run_deploy(DEPLOY_ANDROID, ["--head"],
                                 dict(ANDROID_VARS, STUB_BUILD_NUMBER="17", HAMACA_TARGET=TARGET))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn("fastlane deploy", self.commands())

    def test_builds_and_uploads_with_temporary_signing_files(self):
        self.ship_card(flutter=True)
        result = self.run_android(**dict(ANDROID_VARS, STUB_BUILD_NUMBER="17"))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

        self.assertEqual(
            self.commands(),
            VALIDATION + ["fastlane android next_build_number", "fastlane deploy"],
        )
        self.assert_cwd("fastlane deploy", "/flutter/android")
        self.assertIn("BUILD_NUMBER=17 ", self.line_for("fastlane deploy"))

        props = self.captured("key.properties")
        self.assertIn("keyAlias=upload\n", props)
        self.assertIn("storePassword=storepw\n", props)
        self.assertIn("keyPassword=keypw\n", props)
        self.assertEqual(self.captured("keystore"), "KS")
        self.assertEqual(self.captured("play_exists"), "yes\n")

        self.assertFalse(os.path.exists(os.path.join(self.work, "flutter/android/key.properties")))
        self.assertFalse(os.path.exists(self.captured("storefile").strip()))
        self.assertFalse(os.path.exists(self.captured("playpath").strip()))
        self.assertEqual(os.listdir(self.scratch), [])

    def test_a_missing_google_server_client_id_fails_loud_before_writing_secrets(self):
        env = {k: v for k, v in ANDROID_VARS.items() if k != "GOOGLE_SERVER_CLIENT_ID"}
        result = self.run_deploy(DEPLOY_ANDROID, ["--head"], env)
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)
        self.assertIn(ANDROID_NO_GOOGLE, result.stderr.splitlines())
        self.assertEqual(self.commands(), [])
        self.assertFalse(os.path.exists(os.path.join(self.work, "flutter/android/key.properties")))
        self.assertEqual(os.listdir(self.scratch), [])

    def test_missing_credentials_still_skip_before_the_google_check(self):
        self.ship_card(flutter=True)
        env = {k: v for k, v in ANDROID_VARS.items() if k != "GOOGLE_SERVER_CLIENT_ID"}
        result = self.run_android(**dict(env, ANDROID_KEYSTORE_BASE64=""))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(ANDROID_NO_CREDS, result.stdout.splitlines())
        self.assertNotIn("GOOGLE_SERVER_CLIENT_ID", result.stderr)
        self.assertEqual(self.commands(), [])

    def test_relay_base_url_is_optional(self):
        self.ship_card(flutter=True)
        self.assertNotIn("RELAY_BASE_URL", ANDROID_VARS)
        result = self.run_android(**dict(ANDROID_VARS, STUB_BUILD_NUMBER="17"))
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(self.commands()[-1], "fastlane deploy")


class FlutterGateTest(DeployCase):
    """The RE Code flow's `flutter` gate: validate the Flutter app before merge, but only when the
    card's branch (merge-base with origin/main .. HEAD) touched flutter/. A detection error fails
    toward validating, never toward skipping."""

    SKIP = "flutter_gate: branch did not touch flutter/ — skipping"
    VALIDATING = "flutter_gate: branch touched flutter/ — validating"
    NO_BASE = "flutter_gate: could not compute merge-base with origin/main — validating anyway"
    NO_FLUTTER = "flutter_gate: flutter not found on PATH"

    def setUp(self):
        super().setUp()
        git(self.work, "checkout", "-q", "-b", "card")

    def card_commit(self, flutter):
        files = {"flutter/lib/a.dart": "void a() {}\n"} if flutter else {"lib/a.ex": "a\n"}
        commit(self.work, files, "RE424 the card")

    def gate(self, **env):
        return self.run_deploy(FLUTTER_GATE, env=env)

    def path_without_flutter(self):
        dirs = [os.path.dirname(shutil.which("git")), os.path.dirname(shutil.which("bash")),
                "/usr/bin", "/bin"]
        path = os.pathsep.join(dict.fromkeys(dirs))
        if shutil.which("flutter", path=path):
            self.skipTest("flutter is installed beside git/bash; cannot build a flutter-less PATH")
        return path

    def gate_without_flutter(self):
        return run_script(FLUTTER_GATE, [], self.work, {"PATH": self.path_without_flutter()})

    def test_a_branch_without_flutter_changes_skips(self):
        self.card_commit(flutter=False)
        result = self.gate()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(self.SKIP, result.stdout)
        self.assertEqual(self.commands(), [])

    def test_a_branch_touching_flutter_runs_the_validator(self):
        self.card_commit(flutter=True)
        result = self.gate()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(self.VALIDATING, result.stdout)
        self.assertEqual(self.commands(), VALIDATION)
        for command in VALIDATION:
            self.assert_cwd(command, "/flutter")

    def test_a_failing_flutter_test_fails_the_gate_with_its_status(self):
        commit(self.work, {"flutter/test/a_test.dart": "void main() {}\n"}, "RE424 test")
        result = self.gate(STUB_FLUTTER_FAIL="test")
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)
        self.assertEqual(self.commands()[-1], "flutter test")

    def test_a_failing_analyze_stops_the_validation(self):
        self.card_commit(flutter=True)
        result = self.gate(STUB_FLUTTER_FAIL="analyze")
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)
        self.assertEqual(self.commands(), ["flutter pub get", "flutter analyze"])

    def test_uncommitted_flutter_changes_do_not_count(self):
        self.card_commit(flutter=False)
        dirty = os.path.join(self.work, "flutter", "lib", "dirty.dart")
        os.makedirs(os.path.dirname(dirty), exist_ok=True)
        with open(dirty, "w", encoding="utf-8") as f:
            f.write("void dirty() {}\n")
        result = self.gate()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(self.SKIP, result.stdout)
        self.assertEqual(self.commands(), [])

    def test_a_missing_merge_base_validates_a_flutter_branch_anyway(self):
        self.card_commit(flutter=True)
        git(self.work, "update-ref", "-d", "refs/remotes/origin/main")
        result = self.gate()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(self.NO_BASE, result.stderr)
        self.assertEqual(self.commands(), VALIDATION)

    def test_a_missing_merge_base_validates_a_non_flutter_branch_too(self):
        self.card_commit(flutter=False)
        git(self.work, "update-ref", "-d", "refs/remotes/origin/main")
        result = self.gate()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(self.NO_BASE, result.stderr)
        self.assertEqual(self.commands(), VALIDATION)

    def test_validating_without_flutter_on_path_exits_1(self):
        self.card_commit(flutter=True)
        result = self.gate_without_flutter()
        self.assertEqual(result.returncode, 1, result.stderr + result.stdout)
        self.assertIn(self.NO_FLUTTER, result.stderr)

    def test_skipping_does_not_need_flutter_on_path(self):
        self.card_commit(flutter=False)
        result = self.gate_without_flutter()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(self.SKIP, result.stdout)

    def test_a_commit_with_thousands_of_flutter_paths_validates(self):
        # Enough paths to overflow a pipe buffer: a `git diff | grep -q` under pipefail would
        # SIGPIPE git diff and read as "did not touch flutter/".
        for i in range(3000):
            path = os.path.join(self.work, "flutter", "assets", f"f{i:04d}.txt")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as f:
                f.write(f"{i}\n")
        git(self.work, "add", "flutter")
        git(self.work, "commit", "-q", "-m", "RE424 regenerate assets")
        result = self.gate()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(self.commands(), VALIDATION)

    def target_with_flutter_then_lib_commit(self):
        """origin/exp/flows already carries a flutter/ change; HEAD is one lib/-only commit
        ahead of it."""
        self.push_target({"flutter/lib/exp.dart": "void exp() {}\n"}, "exp flutter change")
        git(self.work, "checkout", "-q", "-b", "card-on-target")
        commit(self.work, {"lib/a.ex": "a\n"}, "RE7 the card")

    def test_the_merge_base_is_with_the_target_branch(self):
        self.target_with_flutter_then_lib_commit()
        result = self.gate(HAMACA_TARGET=TARGET)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(self.SKIP, result.stdout)
        self.assertEqual(self.commands(), [])

    def test_the_same_tree_against_main_validates(self):
        self.target_with_flutter_then_lib_commit()
        result = self.gate()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(self.VALIDATING, result.stdout)
        self.assertEqual(self.commands(), VALIDATION)

    def test_a_missing_target_branch_validates_anyway_naming_it(self):
        self.card_commit(flutter=False)
        result = self.gate(HAMACA_TARGET=TARGET)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn(
            f"flutter_gate: could not compute merge-base with origin/{TARGET} — validating anyway",
            result.stderr,
        )
        self.assertEqual(self.commands(), VALIDATION)

    def test_the_script_never_fetches_checks_out_or_pipes_to_grep(self):
        with open(FLUTTER_GATE, encoding="utf-8") as f:
            code = [line for line in f if not line.lstrip().startswith("#")]
        text = "".join(code)
        for banned in ("git fetch", "git-fetch", "git checkout", "| grep"):
            self.assertNotIn(banned, text)

    def test_the_script_is_executable(self):
        self.assertTrue(os.access(FLUTTER_GATE, os.X_OK))

    def test_flutter_validate_checks_format_without_rewriting_files(self):
        with open(FLUTTER_VALIDATE, encoding="utf-8") as f:
            text = f.read()
        self.assertIn("dart format --output=none --set-exit-if-changed .", text)
        self.assertNotIn("dart format --set-exit-if-changed .", text)


class FastfileTest(unittest.TestCase):
    """The runner deploys need a build-number lane per platform and a read-only `match`."""

    def read(self, path):
        with open(path, encoding="utf-8") as f:
            return f.read()

    def test_both_fastfiles_define_next_build_number(self):
        self.assertIn("lane :next_build_number", self.read(IOS_FASTFILE))
        self.assertIn("lane :next_build_number", self.read(ANDROID_FASTFILE))

    def test_ios_fastfile_gates_match_on_relay_deploy(self):
        self.assertIn("RELAY_DEPLOY", self.read(IOS_FASTFILE))

    def test_ios_fastfile_uploads_the_listing_without_submitting(self):
        text = self.read(IOS_FASTFILE)
        for needle in ("lane :upload_listing", "skip_binary_upload: true",
                       "submit_for_review: false", "automatic_release: false"):
            self.assertIn(needle, text)
        self.assertNotIn("submit_for_review: true", text)

    def test_android_fastfile_passes_one_dart_define_list_to_both_builds(self):
        lines = self.read(ANDROID_FASTFILE).splitlines()
        self.assertEqual(
            [line.strip() for line in lines].count("DART_DEFINES = %w[RELAY_BASE_URL GOOGLE_SERVER_CLIENT_ID]"), 1
        )
        builds = [line for line in lines if "flutter build appbundle" in line]
        self.assertEqual(len(builds), 2, builds)
        for line in builds:
            self.assertIn("#{dart_defines}", line)

    def test_android_fastfile_uploads_the_bundle_without_the_listing_or_review(self):
        text = self.read(ANDROID_FASTFILE)
        lane = text.split("lane :upload_internal do", 1)[1].split("\n  end\n", 1)[0]
        for needle in ("skip_upload_metadata: true", "skip_upload_images: true",
                       "skip_upload_screenshots: true"):
            self.assertIn(needle, lane)
        self.assertNotIn("submit_for_review: true", text)

    @unittest.skipUnless(shutil.which("ruby"), "ruby not on PATH")
    def test_both_fastfiles_are_valid_ruby(self):
        for path in (IOS_FASTFILE, ANDROID_FASTFILE):
            result = subprocess.run(["ruby", "-c", path], capture_output=True, text=True)
            self.assertIn("Syntax OK", result.stdout, path + result.stderr)


LISTING_DIR = os.path.join(REPO_ROOT, "flutter", "ios", "fastlane", "metadata", "en-US")


class StoreListingTest(unittest.TestCase):
    """The committed App Store listing (fastlane `deliver` metadata) is the Hamaca listing and
    fits App Store Connect's field limits, so `upload_listing` never fails on a too-long field."""

    # App Store Connect's character limits per metadata field.
    STORE_LIMITS = {"subtitle.txt": 30, "description.txt": 4000, "keywords.txt": 100,
                    "promotional_text.txt": 170}

    def field(self, name):
        with open(os.path.join(LISTING_DIR, name), encoding="utf-8") as f:
            return f.read().strip()

    def test_name_and_subtitle(self):
        self.assertEqual(self.field("name.txt"), "Hamaca")
        self.assertEqual(self.field("subtitle.txt"), "Hammock Driven Development")

    def test_fields_are_filled_and_within_the_store_limits(self):
        for name, limit in self.STORE_LIMITS.items():
            value = self.field(name)
            self.assertTrue(value, name)
            self.assertLessEqual(len(value), limit, name)

    def test_urls(self):
        self.assertEqual(self.field("support_url.txt"), "https://hamaca.app")
        self.assertEqual(self.field("marketing_url.txt"), "https://hamaca.app")
        self.assertEqual(self.field("privacy_url.txt"), "https://hamaca.app/privacy")


ANDROID_DIR = os.path.join(REPO_ROOT, "flutter", "android")
ANDROID_RES = os.path.join(ANDROID_DIR, "app", "src", "main", "res")
BRAND_ANDROID = os.path.join(REPO_ROOT, "docs", "brand", "exports", "android")
ANDROID_PACKAGE = "app.hamaca.hamaca"
ANDROID_NS = "{http://schemas.android.com/apk/res/android}"


def png_size(path):
    """(width, height) of a PNG, read from its IHDR chunk: bytes 16-24, two big-endian u32s.
    Stdlib only — CI's test environment has no Pillow."""
    with open(path, "rb") as f:
        header = f.read(24)
    return int.from_bytes(header[16:20], "big"), int.from_bytes(header[20:24], "big")


class AndroidAppTest(unittest.TestCase):
    """RE485: the Android app ships as `app.hamaca.hamaca` with the brand adaptive and monochrome
    launcher icons (the docs/brand exports, byte for byte) and the mark-only splash."""

    DENSITIES = ("mdpi", "hdpi", "xhdpi", "xxhdpi", "xxxhdpi")
    LAUNCHER_FILES = ("ic_launcher.png", "ic_launcher_foreground.png",
                      "ic_launcher_background.png", "ic_launcher_monochrome.png")
    SKIPPED_DIRS = {"build", ".gradle", ".dart_tool"}

    def read(self, *parts):
        with open(os.path.join(*parts), encoding="utf-8") as f:
            return f.read()

    def read_bytes(self, *parts):
        with open(os.path.join(*parts), "rb") as f:
            return f.read()

    def block(self, text, key):
        """The text of a column-0 YAML key's block, up to the next column-0 key."""
        match = re.search(rf"^{re.escape(key)}:\n(.*?)(?=^\S|\Z)", text, re.M | re.S)
        self.assertIsNotNone(match, key)
        return match.group(1)

    def style_items(self, folder):
        text = self.read(ANDROID_RES, folder, "styles.xml")
        return {name: value.strip()
                for name, value in re.findall(r'<item name="([^"]+)">([^<]*)</item>', text)}

    def test_no_trace_of_the_old_relay_package_id(self):
        offenders = []
        for root, dirs, files in os.walk(ANDROID_DIR):
            dirs[:] = [d for d in dirs if d not in self.SKIPPED_DIRS]
            for name in files:
                path = os.path.join(root, name)
                with open(path, encoding="utf-8", errors="ignore") as f:
                    text = f.read()
                if "com.jeremylightsmith.relay" in text or "com/jeremylightsmith/relay" in text:
                    offenders.append(os.path.relpath(path, REPO_ROOT))
        self.assertEqual(offenders, [])
        self.assertFalse(os.path.exists(os.path.join(ANDROID_DIR, "app", "src", "main", "kotlin", "com")))

    def test_gradle_namespace_and_application_id(self):
        text = self.read(ANDROID_DIR, "app", "build.gradle.kts")
        self.assertIn(f'namespace = "{ANDROID_PACKAGE}"', text)
        self.assertIn(f'applicationId = "{ANDROID_PACKAGE}"', text)

    def test_main_activity_lives_in_the_package(self):
        text = self.read(ANDROID_DIR, "app", "src", "main", "kotlin", "app", "hamaca", "hamaca",
                         "MainActivity.kt")
        self.assertEqual(text.splitlines()[0], f"package {ANDROID_PACKAGE}")
        self.assertIn("class MainActivity : FlutterActivity()", text)

    def test_fastlane_appfile_package_name(self):
        self.assertIn(f'package_name("{ANDROID_PACKAGE}")',
                      self.read(ANDROID_DIR, "fastlane", "Appfile"))

    def test_manifest_label_and_icon(self):
        text = self.read(ANDROID_DIR, "app", "src", "main", "AndroidManifest.xml")
        self.assertIn('android:label="Hamaca"', text)
        self.assertIn('android:icon="@mipmap/ic_launcher"', text)

    def test_adaptive_icon_uses_the_three_brand_layers(self):
        root = ET.parse(os.path.join(ANDROID_RES, "mipmap-anydpi-v26", "ic_launcher.xml")).getroot()
        self.assertEqual(root.tag, "adaptive-icon")
        layers = {child.tag: child.get(ANDROID_NS + "drawable") for child in root}
        self.assertEqual(layers, {"background": "@mipmap/ic_launcher_background",
                                  "foreground": "@mipmap/ic_launcher_foreground",
                                  "monochrome": "@mipmap/ic_launcher_monochrome"})

    def test_launcher_pngs_are_the_brand_exports_byte_for_byte(self):
        for density in self.DENSITIES:
            for name in self.LAUNCHER_FILES:
                with self.subTest(density=density, file=name):
                    self.assertTrue(
                        self.read_bytes(ANDROID_RES, f"mipmap-{density}", name)
                        == self.read_bytes(BRAND_ANDROID, f"mipmap-{density}", name),
                        "differs from docs/brand/exports/android")

    def assert_android12_splash(self, folder, background):
        items = self.style_items(folder)
        self.assertEqual(items.get("android:windowSplashScreenBackground", "").lower(),
                         background.lower())
        self.assertIn("android:windowSplashScreenAnimatedIcon", items)
        self.assertNotIn("android:windowSplashScreenIconBackgroundColor",
                         self.read(ANDROID_RES, folder, "styles.xml"))

    def test_android12_light_splash_is_the_mark_alone_on_white(self):
        self.assert_android12_splash("values-v31", "#FFFFFF")

    def test_android12_dark_splash_is_the_mark_alone_on_ink(self):
        self.assert_android12_splash("values-night-v31", "#1E252E")

    def test_pubspec_generates_the_android_splash_but_not_the_android_icons(self):
        text = self.read(REPO_ROOT, "flutter", "pubspec.yaml")
        splash = self.block(text, "flutter_native_splash")
        self.assertIn("android: true", splash)
        android12 = re.search(r"^(\s+)android_12:\n((?:\1\s+.*\n)+)", splash, re.M)
        self.assertIsNotNone(android12, splash)
        sub = android12.group(2)
        mark = "assets/branding/splash_mark_android12.png"
        self.assertRegex(sub, rf'\bimage: "?{re.escape(mark)}"?')
        self.assertRegex(sub, rf'\bimage_dark: "?{re.escape(mark)}"?')
        self.assertIn('color: "#ffffff"', sub)
        self.assertIn('color_dark: "#1E252E"', sub)
        self.assertNotIn("icon_background_color", splash)

        icons = self.block(text, "flutter_launcher_icons")
        for line in ("ios: true", "android: false",
                     'image_path_ios: "assets/branding/app_icon_1024.png"',
                     'image_path_ios_dark_transparent: "assets/branding/app_icon_1024_dark.png"',
                     'image_path_ios_tinted_grayscale: "assets/branding/app_icon_1024_tinted.png"'):
            self.assertIn(line, icons)

    def test_android12_splash_mark_is_the_960_brand_export(self):
        export = os.path.join(BRAND_ANDROID, "splash-mark-android12.png")
        asset = os.path.join(REPO_ROOT, "flutter", "assets", "branding", "splash_mark_android12.png")
        self.assertEqual(png_size(export), (960, 960))
        self.assertEqual(png_size(asset), (960, 960))
        self.assertEqual(self.read_bytes(export), self.read_bytes(asset))

    def test_png_size_reads_the_ihdr_header(self):
        header = (b"\x89PNG\r\n\x1a\n" + (13).to_bytes(4, "big") + b"IHDR"
                  + (7).to_bytes(4, "big") + (3).to_bytes(4, "big"))
        self.assertEqual(len(header), 24)
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "tiny.png")
            with open(path, "wb") as f:
                f.write(header)
            self.assertEqual(png_size(path), (7, 3))


PLAY_LISTING_DIR = os.path.join(ANDROID_DIR, "fastlane", "metadata", "android", "en-US")
STORE_SCREENSHOTS = os.path.join(BIN, "store-screenshots.mjs")
IOS_SCREENSHOTS = os.path.join(REPO_ROOT, "flutter", "ios", "fastlane", "screenshots", "en-US")
PLAY_SCREENSHOTS = os.path.join(PLAY_LISTING_DIR, "images", "phoneScreenshots")
SCREENSHOT_NAMES = ["01_needs_you.png", "02_board.png", "03_review.png", "04_answer.png"]
FEATURE_GRAPHIC_SVG = os.path.join(REPO_ROOT, "docs", "brand", "svg", "feature-graphic.svg")


class PlayListingTest(unittest.TestCase):
    """RE485: the committed Play listing (fastlane `supply` metadata) is the Hamaca listing: its
    text fits Play's field limits, the icon and feature graphic are the brand exports byte for
    byte, and the four framed screenshots are 1080x1920 — with the iOS set left untouched."""

    # Google Play's character limits per listing field.
    PLAY_LIMITS = {"title.txt": 30, "short_description.txt": 80, "full_description.txt": 4000}

    def field(self, name):
        with open(os.path.join(PLAY_LISTING_DIR, name), encoding="utf-8") as f:
            return f.read().strip()

    def read_bytes(self, *parts):
        with open(os.path.join(*parts), "rb") as f:
            return f.read()

    def test_title_and_short_description(self):
        self.assertEqual(self.field("title.txt"), "Hamaca")
        self.assertEqual(self.field("short_description.txt"), "Hammock Driven Development")

    def test_full_description_is_the_app_store_description_byte_for_byte(self):
        play = self.read_bytes(PLAY_LISTING_DIR, "full_description.txt")
        self.assertEqual(play, self.read_bytes(LISTING_DIR, "description.txt"))
        text = play.decode("utf-8")
        self.assertTrue(text.strip())
        self.assertLessEqual(len(text), 4000)

    def test_fields_are_filled_and_within_the_play_limits(self):
        for name, limit in self.PLAY_LIMITS.items():
            with self.subTest(field=name):
                value = self.field(name)
                self.assertTrue(value, name)
                self.assertLessEqual(len(value), limit, name)

    def test_icon_is_the_512_play_store_brand_export(self):
        icon = os.path.join(PLAY_LISTING_DIR, "images", "icon.png")
        self.assertEqual(png_size(icon), (512, 512))
        self.assertEqual(self.read_bytes(icon), self.read_bytes(BRAND_ANDROID, "play-store-512.png"))

    def test_feature_graphic_is_the_1024x500_brand_export(self):
        listing = os.path.join(PLAY_LISTING_DIR, "images", "featureGraphic.png")
        export = os.path.join(BRAND_ANDROID, "feature-graphic.png")
        self.assertEqual(png_size(listing), (1024, 500))
        self.assertEqual(png_size(export), (1024, 500))
        self.assertEqual(self.read_bytes(listing), self.read_bytes(export))

    def test_feature_graphic_svg_is_the_brand_lockup(self):
        with open(FEATURE_GRAPHIC_SVG, encoding="utf-8") as f:
            text = f.read()
        self.assertIn('width="1024" height="500"', text)
        self.assertRegex(text, r'<rect width="1024" height="500" fill="#FFFFFF"/>')
        self.assertRegex(text, r'<text [^>]*fill="#1E252E"[^>]*>Hamaca</text>')
        self.assertRegex(text, r'<text [^>]*fill="#6339D0"[^>]*>Hammock Driven Development</text>')

    def assert_screenshot_set(self, folder, size):
        self.assertEqual(sorted(os.listdir(folder)), SCREENSHOT_NAMES)
        for name in SCREENSHOT_NAMES:
            with self.subTest(screenshot=name):
                self.assertEqual(png_size(os.path.join(folder, name)), size)

    def test_play_screenshots_are_the_four_shots_at_1080x1920(self):
        self.assert_screenshot_set(PLAY_SCREENSHOTS, (1080, 1920))

    def test_ios_screenshots_are_unchanged_at_1320x2868(self):
        self.assert_screenshot_set(IOS_SCREENSHOTS, (1320, 2868))

    @unittest.skipUnless(shutil.which("node"), "node is not on PATH")
    def test_store_screenshots_rejects_an_unknown_target_without_writing(self):
        shots = [os.path.join(folder, name)
                 for folder in (IOS_SCREENSHOTS, PLAY_SCREENSHOTS)
                 for name in SCREENSHOT_NAMES]
        before = {path: os.stat(path).st_mtime_ns for path in shots if os.path.exists(path)}
        result = subprocess.run(["node", STORE_SCREENSHOTS, "watchos"], cwd=REPO_ROOT,
                                capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("usage: node bin/store-screenshots.mjs [ios|android]", result.stderr)
        after = {path: os.stat(path).st_mtime_ns for path in shots if os.path.exists(path)}
        self.assertEqual(after, before)


if __name__ == "__main__":
    unittest.main()
