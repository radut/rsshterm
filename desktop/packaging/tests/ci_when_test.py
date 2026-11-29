"""When each job runs (owner, 2026-11-28; devops standards/app-pipelines.md "When pipelines run").

Every push and MR runs only `test`. `build`, `release` and `deliver` run only on a version tag: rsshd-v<ver> (the
daemon), desktop-v<ver> (the desktop, Linux + the DMG on the Mac), app-v<ver>[-b<n>] (the iPhone app + the Mac App
Store edition: both TestFlight jobs, automatically). Exceptions on main: the site (release:pages-refresh,
release:pages, deliver:github-pages) when its source changes or the static-sites pipeline triggers main, and the DMG
attach (release:desktop-mac-dmg*) in the pipeline a desktop tag starts or after a by-hand pin commit.

The rules are evaluated here with a small interpreter of the `if:` expressions this file uses (==, !=, =~, !~, &&,
||, parentheses, $VAR); `changes:` and `exists:` count as matching (the worst case: a job they gate can run).

Run (repo root): python3 -m unittest discover -s desktop/packaging/tests -p 'ci_*_test.py'
"""
import re
import unittest

from ci_layout_test import jobs, load, resolve

TOKEN = re.compile(r'\s*(\|\||&&|==|!=|=~|!~|\(|\)|"[^"]*"|/(?:\\.|[^/])*/|\$[A-Za-z_][A-Za-z0-9_]*)')


def tokens(expr):
    pos, out = 0, []
    while pos < len(expr.rstrip()):
        m = TOKEN.match(expr, pos)
        if not m:
            raise ValueError(f"cannot parse {expr!r} at {pos}")
        out.append(m.group(1))
        pos = m.end()
    return out


def evaluate(expr, env):
    toks = tokens(expr)
    i = 0

    def peek():
        return toks[i] if i < len(toks) else None

    def take():
        nonlocal i
        i += 1
        return toks[i - 1]

    def atom():
        t = take()
        if t == "(":
            v = disj()
            assert take() == ")"
            return v
        if t.startswith("$"):
            return env.get(t[1:], "")
        if t.startswith('"'):
            return t[1:-1]
        if t.startswith("/"):
            return ("re", t[1:-1])
        raise ValueError(f"unexpected {t!r} in {expr!r}")

    def comparison():
        left = atom()
        if peek() in ("==", "!=", "=~", "!~"):
            op, right = take(), atom()
            if op in ("==", "!="):
                return (left == right) == (op == "==")
            hit = re.search(right[1], left or "") is not None
            return hit == (op == "=~")
        return bool(left) if not isinstance(left, tuple) else True

    def conj():
        v = comparison()
        while peek() == "&&":
            take()
            v = comparison() and v
        return v

    def disj():
        v = conj()
        while peek() == "||":
            take()
            v = conj() or v
        return v

    result = disj()
    assert i == len(toks), f"trailing tokens in {expr!r}"
    return result


def runs(ci, job, env):
    """(present, when) of a job in a pipeline with these variables."""
    rules = job.get("rules")
    if rules is None:
        return True, job.get("when", "on_success")
    for rule in resolve(ci, rules):
        if "if" in rule and not evaluate(rule["if"], env):
            continue
        when = rule.get("when", "on_success")
        return when != "never", when
    return False, "never"


BASE = {"CI_DEFAULT_BRANCH": "main"}
CONTEXTS = {
    "main push": {"CI_COMMIT_BRANCH": "main", "CI_PIPELINE_SOURCE": "push"},
    "branch push": {"CI_COMMIT_BRANCH": "feature", "CI_PIPELINE_SOURCE": "push"},
    "merge request": {"CI_PIPELINE_SOURCE": "merge_request_event", "CI_MERGE_REQUEST_IID": "1"},
    "main triggered (site)": {"CI_COMMIT_BRANCH": "main", "CI_PIPELINE_SOURCE": "pipeline"},
    "main DMG attach": {"CI_COMMIT_BRANCH": "main", "CI_PIPELINE_SOURCE": "pipeline", "MACOS_DMG_SHA256": "ab" * 32,
                        "MACOS_DMG_NAME": "rsshterm_1.0.3_macos_universal.dmg", "MACOS_DMG_VERSION": "1.0.3"},
    "main DMG attach by hand (api)": {"CI_COMMIT_BRANCH": "main", "CI_PIPELINE_SOURCE": "api",
                                      "MACOS_DMG_SHA256": "ab" * 32, "MACOS_DMG_VERSION": "1.0.3",
                                      "MACOS_DMG_NAME": "rsshterm_1.0.3_macos_universal.dmg"},
    "main links (RELEASE_LINKS)": {"CI_COMMIT_BRANCH": "main", "CI_PIPELINE_SOURCE": "pipeline", "RELEASE_LINKS": "1"},
    "desktop tag": {"CI_COMMIT_TAG": "desktop-v1.0.3", "CI_PIPELINE_SOURCE": "push"},
    "rsshd tag": {"CI_COMMIT_TAG": "rsshd-v1.2.3", "CI_PIPELINE_SOURCE": "push"},
    "app tag": {"CI_COMMIT_TAG": "app-v1.0.0", "CI_PIPELINE_SOURCE": "push"},
    "app -b tag": {"CI_COMMIT_TAG": "app-v1.0.0-b1", "CI_PIPELINE_SOURCE": "push"},
}
SITE = {"release:pages-refresh", "release:pages", "deliver:github-pages"}
ATTACH = {"release:desktop-mac-dmg", "release:desktop-mac-dmg-gitlab", "release:desktop-mac-dmg-github",
          "release:pages", "deliver:github-pages"}
TESTFLIGHT = {"deliver:testflight-ios", "deliver:testflight-mac-cloud"}
APPSTORE = {"deliver:appstore-ios", "deliver:appstore-mac"}


class When(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ci = load()
        cls.jobs = jobs(cls.ci)
        defaults = {k: str(v) for k, v in cls.ci["variables"].items() if not isinstance(v, dict)}
        cls.present = {}
        for name, ctx in CONTEXTS.items():
            env = {**defaults, **BASE, **ctx}
            cls.present[name] = {n: runs(cls.ci, j, env) for n, j in cls.jobs.items()}
            cls.present[name] = {n: w for n, (p, w) in cls.present[name].items() if p}

    def outside_test(self, ctx):
        return {n for n in self.present[ctx] if not n.startswith("test:")}

    def test_pushes_and_merge_requests_run_only_test(self):
        for ctx in ("main push", "branch push", "merge request"):
            # main: the site when its source changes, and the by-hand DMG pin commit (desktop/packaging/macos-dmg.sha256),
            # which attaches a DMG to a release a desktop tag already published.
            # and the TestFlight builds of the next app version (the model pipeline: a push to main).
            allowed = SITE | ATTACH | TESTFLIGHT if ctx == "main push" else set()
            self.assertEqual(self.outside_test(ctx) - allowed, set(), ctx)

    def test_main_runs_the_site_and_the_dmg_attach_only(self):
        self.assertLessEqual(self.outside_test("main triggered (site)"), SITE)
        self.assertLessEqual(self.outside_test("main DMG attach"), ATTACH)
        self.assertEqual(self.outside_test("main DMG attach by hand (api)"), self.outside_test("main DMG attach"))
        self.assertLessEqual({"release:desktop-mac-dmg", "release:pages"}, self.outside_test("main DMG attach"))

    def test_links_pipeline_moves_only_the_links(self):
        self.assertEqual(self.outside_test("main links (RELEASE_LINKS)"), {"deliver:github-pages"})

    def test_app_tag_delivers_both_testflight_builds_automatically(self):
        got = self.present["app tag"]
        for n in TESTFLIGHT:
            self.assertIn(n, got)
            self.assertEqual(got[n], "on_success", f"{n} must start by itself on the tag")
        self.assertEqual(self.outside_test("app tag"), TESTFLIGHT | APPSTORE, "an app tag builds nothing else")
        for n in APPSTORE:
            self.assertEqual(got[n], "on_success", f"{n}: pushing the tag is the owner's Submit for Review")

    def test_main_push_delivers_the_next_version_to_testflight_without_submitting(self):
        got = self.present["main push"]
        for n in TESTFLIGHT:
            self.assertEqual(got.get(n), "on_success", n)
        self.assertFalse(APPSTORE & set(got))

    def test_b_tags_are_gone(self):
        self.assertEqual(self.outside_test("app -b tag"), set())

    def test_desktop_tag_builds_and_releases_the_desktop_only(self):
        out = self.outside_test("desktop tag")
        self.assertLessEqual({"build:desktop-linux", "build:desktop-linux-deb", "release:desktop", "release:pages",
                              "release:desktop-gitlab", "release:github", "build:desktop-mac-dmg"}, out)
        self.assertFalse(out & TESTFLIGHT)
        self.assertFalse({n for n in out if "rsshd" in n})

    def test_rsshd_tag_builds_and_releases_the_daemon_only(self):
        out = self.outside_test("rsshd tag")
        self.assertLessEqual({"build:rsshd", "release:rsshd", "release:pages", "release:github"}, out)
        self.assertFalse(out & TESTFLIGHT)
        self.assertFalse({n for n in out if "desktop" in n})

    def test_no_manual_testflight_button(self):
        for ctx, got in self.present.items():
            for n in TESTFLIGHT & set(got):
                self.assertNotEqual(got[n], "manual", f"{n} in {ctx}")

    def test_interpreter(self):
        env = {"A": "x", "T": "app-v1.0.0-b2"}
        self.assertTrue(evaluate('$A == "x" && $T =~ /^app-v[0-9]+\\.[0-9]+\\.[0-9]+(-b[0-9]+)?$/', env))
        self.assertFalse(evaluate('$B', env))
        self.assertTrue(evaluate('$B || ($A != "y")', env))


if __name__ == "__main__":
    unittest.main()
