"""Cloud first, the Mac only for its own jobs: the rules of .gitlab-ci.yml (docs/desktop/release.md "Cloud and Mac").

- Only build:desktop-mac-dmg runs on the shared macos runner (tag $MAC_RUNNER_TAG), in resource_group rssh-macos;
  TestFlight uploads come only from Xcode Cloud (deliver:testflight-ios, deliver:testflight-mac-cloud).
- No cloud job needs a Mac job, directly or through another job: a release never waits for the Mac.
- build:desktop-mac-dmg starts with the tag, needs nothing, may fail alone, and gets only the Developer ID
  (environment macos-dmg, the only job in it), never the release keys.
- release:desktop-mac-dmg-start (cloud) waits for the DMG and for the published release, then starts (trigger API) the attach pipeline on
  main with the DMG's name and sha256; that pipeline runs release:desktop-mac-dmg (keys in environment rsshd-release) and
  never release:pages-refresh.
- The signing jobs keep their protected environments.

Run (repo root): python3 -m unittest discover -s desktop/packaging/tests -p 'ci_*_test.py'
"""
import os
import unittest

import yaml

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
MAC_JOBS = {"build:desktop-mac-dmg"}
# Every job, named <stage>:<component>-<platform>[-<what>] (devops/coord standards/app-pipelines.md).
STANDARD_JOBS = {
    "deliver:appstore-ios",
    "deliver:appstore-mac",
    "build:desktop-linux",
    "build:desktop-linux-appimage",
    "build:desktop-linux-appimage-arm64",
    "build:desktop-linux-arm64",
    "build:desktop-linux-deb",
    "build:desktop-mac-cloud",
    "build:desktop-mac-dmg",
    "build:desktop-ppa-source",
    "build:ios-freerdp-xcframework",
    "build:rsshd",
    "build:rsshd-ppa-source",
    "deliver:github-pages",
    "release:pages",
    "release:pages-refresh",
    "deliver:ppa-desktop",
    "deliver:ppa-rsshd",
    "deliver:ppa-swift-toolchain",
    "deliver:testflight-ios",
    "deliver:testflight-mac-cloud",
    "release:desktop",
    "release:desktop-gitlab",
    "release:desktop-mac-dmg",
    "release:desktop-mac-dmg-github",
    "release:desktop-mac-dmg-gitlab",
    "release:desktop-mac-dmg-start",
    "release:github",
    "release:links",
    "release:rsshd",
    "release:rsshd-gitlab",
    "test:desktop-checks",
    "test:desktop-core",
    "test:desktop-linux-app",
    "build:desktop-linux-appimage-check",
    "test:desktop-mac-cloud",
    "test:desktop-site",
    "test:ios-preflight",
    "test:ios-remote-desktop",
    "test:ios-swift",
    "test:legal-notices",
    "test:ppa-desktop",
    "test:ppa-rsshd",
    "test:release-github",
    "test:rsshd",
    "test:rsshd-apt-repo",
    "test:rsshd-checks",
    "test:rsshd-lintian",
    "test:rsshd-linux-install",
    "test:rsshd-package",
}


class _Loader(yaml.SafeLoader):
    pass


_Loader.add_constructor("!reference", lambda loader, node: {"!reference": loader.construct_sequence(node)})


def load():
    with open(os.path.join(ROOT, ".gitlab-ci.yml")) as f:
        return yaml.load(f, Loader=_Loader)


def resolve(ci, value):
    """Expands !reference [job, key] (one level is all this file uses) inside a list of rules."""
    if isinstance(value, dict) and "!reference" in value:
        job, key = value["!reference"]
        return resolve(ci, ci[job][key])
    if isinstance(value, list):
        out = []
        for item in value:
            r = resolve(ci, item)
            out.extend(r if isinstance(item, dict) and "!reference" in item and isinstance(r, list) else [r])
        return out
    return value


def merged(ci, name):
    """A job with its `extends` applied (shallow, like GitLab for these keys)."""
    job = ci[name]
    parents = job.get("extends", [])
    out = {}
    for p in [parents] if isinstance(parents, str) else parents:
        out.update(merged(ci, p))
    out.update(job)
    return out


def jobs(ci):
    reserved = {"workflow", "variables", "stages", "default", "include"}
    return {k: merged(ci, k) for k in ci if not k.startswith(".") and k not in reserved}


def needs_of(job):
    return [n if isinstance(n, str) else n["job"] for n in job.get("needs", []) or []]


class CloudFirst(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ci = load()
        cls.jobs = jobs(cls.ci)

    def test_stages_and_names_follow_the_standard(self):
        self.assertEqual(self.ci["stages"], ["test", "build", "release", "deliver"])
        self.assertEqual(set(self.jobs), STANDARD_JOBS)
        for name, job in self.jobs.items():
            self.assertEqual(job.get("stage"), name.split(":", 1)[0], name)

    def test_pages_deploys_from_its_job(self):
        self.assertIs(self.jobs["release:pages"].get("pages"), True)

    def test_mac_runner_tag(self):
        self.assertEqual(self.ci["variables"]["MAC_RUNNER_TAG"], "macos")

    def test_only_mac_jobs_use_the_mac_runner(self):
        on_mac = {n for n, j in self.jobs.items()
                  if "$MAC_RUNNER_TAG" in (j.get("tags") or []) or "macos" in (j.get("tags") or [])}
        self.assertEqual(on_mac, MAC_JOBS)

    def test_mac_jobs_run_one_at_a_time(self):
        # The Mac runner is shared by every app (concurrent=2): rSSH's own Mac jobs serialise on one resource group,
        # nothing relies on the runner's concurrency.
        groups = {self.jobs[n].get("resource_group") for n in MAC_JOBS}
        self.assertEqual(groups, {"rssh-macos"})
        for n in MAC_JOBS:
            self.assertEqual(self.jobs[n]["tags"], ["$MAC_RUNNER_TAG"], n)

    def test_no_cloud_job_waits_for_the_mac(self):
        def closure(name, seen):
            for n in needs_of(self.jobs[name]):
                if n not in seen:
                    seen.add(n)
                    closure(n, seen)
            return seen
        allowed = {"release:desktop-mac-dmg-start"}  # the one cloud job that exists to wait for the DMG
        for name in self.jobs:
            if name in MAC_JOBS or name in allowed:
                continue
            self.assertFalse(closure(name, set()) & MAC_JOBS, f"{name} waits for a Mac job")

    def test_dmg_job(self):
        j = self.jobs["build:desktop-mac-dmg"]
        self.assertEqual(j.get("needs"), [])
        self.assertIs(j.get("allow_failure"), True)
        # The Developer ID (DEVELOPER_ID_*) is scoped to environment macos-dmg; never the release keys (rsshd-release).
        self.assertEqual(j.get("environment"), {"name": "macos-dmg", "deployment_tier": "production"})
        self.assertIn("desktop/packaging/scripts/ci-macos-dmg.sh", " ".join(j["script"]))
        self.assertIn("dotenv", j["artifacts"]["reports"])
        rules = resolve(self.ci, j["rules"])
        self.assertEqual(rules[0], {"if": '$DESKTOP_DMG != "on"', "when": "never"})
        self.assertIn({"if": "$CI_COMMIT_TAG =~ /^desktop-v[0-9]+\\.[0-9]+\\.[0-9]+$/"}, rules)
        self.assertEqual(self.ci["variables"]["DESKTOP_DMG"], "on")

    def test_only_the_dmg_job_gets_the_developer_id(self):
        def env(j):
            e = j.get("environment")
            return e.get("name") if isinstance(e, dict) else e
        self.assertEqual({n for n, j in self.jobs.items() if env(j) == "macos-dmg"}, {"build:desktop-mac-dmg"})

    def test_appstore_jobs_submit_the_build_of_their_testflight_job(self):
        for plat, tf in (("ios", "deliver:testflight-ios"), ("mac", "deliver:testflight-mac-cloud")):
            j = self.jobs[f"deliver:appstore-{plat}"]
            self.assertEqual(needs_of(j), [tf])
            self.assertIn("xcode-cloud.sh submit", " ".join(j["script"]))
        self.assertIn("dotenv", self.jobs["deliver:testflight-ios"]["artifacts"]["reports"])

    def test_tag_jobs_refuse_a_tag_off_main(self):
        # Every tag job that builds, uploads or submits checks the tag's commit is on main (packaging/ci/tag-on-main.sh;
        # the app jobs through app-tag-check.sh).
        for name in ("release:rsshd", "release:desktop", "build:desktop-mac-dmg", "deliver:ppa-rsshd",
                     "deliver:ppa-desktop", "deliver:ppa-swift-toolchain"):
            j = self.jobs[name]
            text = " ".join((j.get("before_script") or []) + (j.get("script") or []))
            self.assertIn("packaging/ci/tag-on-main.sh", text, name)
        for name in ("deliver:testflight-ios", "deliver:testflight-mac-cloud", "deliver:appstore-ios",
                     "deliver:appstore-mac"):
            j = self.jobs[name]
            self.assertIn("app-tag-check.sh", " ".join((j.get("before_script") or []) + (j.get("script") or [])), name)
        self.assertIn("tag-on-main.sh", open(os.path.join(ROOT, "apple/scripts/app-tag-check.sh")).read())

    def test_no_trigger_bridges(self):
        # GitLab refuses this project's `trigger:` bridges on the Free plan (invalid_bridge_trigger, with or without
        # forwarded variables, 2026-11-29); the job-token trigger API works. So no job may use `trigger:`.
        self.assertEqual({n for n, j in self.jobs.items() if "trigger" in j}, set())

    def start_call(self, name):
        script = " ".join(self.jobs[name]["script"])
        self.assertIn("token=$CI_JOB_TOKEN", script)
        self.assertIn("ref=$CI_DEFAULT_BRANCH", script)
        self.assertIn("/projects/$CI_PROJECT_ID/trigger/pipeline", script)
        return script

    def test_attach_start(self):
        j = self.jobs["release:desktop-mac-dmg-start"]
        self.assertNotIn("tags", j)
        script = self.start_call("release:desktop-mac-dmg-start")
        for v in ("MACOS_DMG_VERSION", "MACOS_DMG_NAME", "MACOS_DMG_SHA256"):
            self.assertIn(f'--form-string "variables[{v}]=${v}"', script)
        self.assertIn("grep -Eqx '[0-9a-f]{64}'", script)
        self.assertTrue({"build:desktop-mac-dmg", "release:desktop-gitlab", "release:github", "release:links"}
                        <= set(needs_of(j)))
        self.assertEqual(resolve(self.ci, j["rules"]), resolve(self.ci, self.jobs["build:desktop-mac-dmg"]["rules"]))

    def test_links_start(self):
        # The links pipeline only moves the README/page links (deliver:github-pages): RELEASE_LINKS keeps
        # release:pages-refresh out of it, so it can never deploy an older site over the DMG attach's.
        self.assertIn("variables[RELEASE_LINKS]=1", self.start_call("release:links"))
        refresh = resolve(self.ci, self.ci[".pages-refresh"]["rules"])
        self.assertIn({"if": "$RELEASE_LINKS", "when": "never"}, refresh)

    def test_attach_pipeline_on_main(self):
        rules = resolve(self.ci, self.ci[".desktop-macos-attach"]["rules"])
        self.assertIn({"if": '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH && $CI_PIPELINE_SOURCE =~ /^(pipeline|api)$/ '
                             '&& $MACOS_DMG_SHA256'}, rules)
        refresh = resolve(self.ci, self.ci[".pages-refresh"]["rules"])
        self.assertIn({"if": "$MACOS_DMG_SHA256", "when": "never"}, refresh)
        script = " ".join(self.jobs["release:desktop-mac-dmg"]["script"])
        self.assertIn("MACOS_DMG_PIN", script)
        self.assertEqual(self.jobs["release:desktop-mac-dmg"]["environment"]["name"], "rsshd-release")

    def test_release_keys_stay_in_their_environments(self):
        for name in ("release:rsshd", "release:desktop", "release:pages-refresh", "release:desktop-mac-dmg"):
            self.assertEqual(self.jobs[name]["environment"]["name"], "rsshd-release", name)
        for name in ("release:github", "release:desktop-mac-dmg-github", "deliver:github-pages"):
            self.assertEqual(self.jobs[name]["environment"]["name"], "github-release", name)

    def test_release_does_not_need_the_dmg(self):
        self.assertNotIn("build:desktop-mac-dmg", needs_of(self.jobs["release:desktop"]))

    def test_testflight_only_through_xcode_cloud(self):
        # Owner, 2026-11-28: TestFlight / App Store uploads come from Xcode Cloud only, never from the Mac.
        uploads = {n for n in self.jobs if n.startswith("deliver:testflight")}
        self.assertEqual(uploads, {"deliver:testflight-ios", "deliver:testflight-mac-cloud"})
        for n in uploads:
            self.assertNotIn("tags", self.jobs[n], n)
            self.assertIn("apple/scripts/xcode-cloud.sh", " ".join(self.jobs[n].get("script") or
                                                                    self.ci[".apple-xcode-cloud"]["script"]), n)
        self.assertNotIn("MAC_APPSTORE_UPLOAD", self.ci["variables"])

if __name__ == "__main__":
    unittest.main()
