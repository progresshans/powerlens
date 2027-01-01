import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_DIR = REPOSITORY_ROOT / "script"
WORKFLOWS = REPOSITORY_ROOT / ".github" / "workflows"
sys.path.insert(0, str(SCRIPT_DIR))

from replace_feed_notes import main, replace_notes  # noqa: E402


def item(version, notes, build="51", description=None):
    if description is None:
        description = (
            '<description sparkle:format="markdown">'
            f"<![CDATA[{notes}]]></description>"
        )
    return f"""        <item>
            <title>{version}</title>
            <sparkle:version>{build}</sparkle:version>
            <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
            {description}
            <enclosure url="https://example.com/PowerLens-{version}.app.zip" length="42" type="application/octet-stream" sparkle:edSignature="c2ln+/=="/>
        </item>
"""


def feed(*items):
    return (
        '<?xml version="1.0" standalone="yes"?>\n'
        '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"'
        ' version="2.0">\n    <channel>\n        <title>PowerLens</title>\n'
        + "".join(items)
        + "    </channel>\n</rss>"
    )


class ReplaceNotesTests(unittest.TestCase):
    def test_only_the_notes_change(self):
        before = feed(item("0.9.8", "## Added\n\n- A & B < C\n"))
        after = replace_notes(before, "0.9.8", "## Added\n\n- **Name:** Short ≤ 1W.\n")
        self.assertEqual(
            after,
            feed(item("0.9.8", "## Added\n\n- **Name:** Short ≤ 1W.\n")),
        )

    def test_other_versions_keep_their_notes(self):
        before = feed(item("0.9.8", "new\n"), item("0.9.7", "old\n", build="46"))
        self.assertEqual(
            replace_notes(before, "0.9.7", "changed"),
            feed(item("0.9.8", "new\n"), item("0.9.7", "changed\n", build="46")),
        )

    def test_replacing_twice_gives_the_same_feed(self):
        once = replace_notes(feed(item("0.9.8", "old\n")), "0.9.8", "new")
        self.assertEqual(replace_notes(once, "0.9.8", "new"), once)

    def test_anything_unclear_is_refused(self):
        plain = "<description>Plain</description>"
        for name, text, version, notes in (
            ("missing version", feed(item("0.9.7", "x")), "0.9.8", "new"),
            ("same version twice", feed(item("0.9.8", "x"), item("0.9.8", "y")), "0.9.8", "new"),
            ("no description", feed(item("0.9.8", "", description="")), "0.9.8", "new"),
            ("plain description", feed(item("0.9.8", "", description=plain)), "0.9.8", "new"),
            ("two descriptions", feed(item("0.9.8", "", description=plain * 2)), "0.9.8", "new"),
            ("alpha version", feed(item("0.9.8-alpha.1", "x")), "0.9.8-alpha.1", "new"),
            ("empty notes", feed(item("0.9.8", "x")), "0.9.8", " \n"),
            ("notes that end early", feed(item("0.9.8", "x")), "0.9.8", "a ]]> b"),
            ("a control character", feed(item("0.9.8", "x")), "0.9.8", "a \x00 b"),
        ):
            with self.subTest(name), self.assertRaises((SyntaxError, ValueError)):
                replace_notes(text, version, notes)

    def test_a_refusal_writes_no_feed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "feed.xml").write_text("<rss>", encoding="utf-8")
            (root / "notes.md").write_text("new", encoding="utf-8")
            arguments = [str(root / "feed.xml"), "0.9.8", str(root / "notes.md"), str(root / "out.xml")]
            self.assertEqual(main(arguments), 1)
            self.assertFalse((root / "out.xml").exists())


class PrepareNotesTests(unittest.TestCase):
    MARKERS = (
        "<!-- powerlens-release-run-id: 42 -->\n"
        "<!-- powerlens-release-sha: abc123 -->\n"
    )

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        changelog = (REPOSITORY_ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
        self.version = re.search(r"^## \[(\d+\.\d+\.\d+)\]", changelog, re.M).group(1)
        self.live = self.root / "live"
        self.live.mkdir()
        self.write_feeds(self.version)
        self.tool("curl", 'while (($# > 1)); do [[ "$1" == --output ]] && out="$2"; shift; done\n'
                          'name="${1##*/}"; cp "$FAKE_LIVE/${name%%\\?*}" "$out"')
        self.tool("gh", 'cat "$FAKE_LIVE/body.md"')
        (self.live / "body.md").write_text("# Old\n\n" + self.MARKERS, encoding="utf-8")

    def write_feeds(self, version):
        (self.live / "appcast.xml").write_text(feed(item(version, "old\n")), encoding="utf-8")
        alpha = feed(item("99.0.0-alpha.1", "alpha\n", build="99"))
        (self.live / "appcast-alpha.xml").write_text(alpha, encoding="utf-8")

    def tool(self, name, body):
        path = self.root / "bin" / name
        path.parent.mkdir(exist_ok=True)
        path.write_text(f"#!/usr/bin/env bash\nset -euo pipefail\n{body}\n", encoding="utf-8")
        path.chmod(0o755)

    def prepare(self, version=None):
        self.output = self.root / "output"
        environment = dict(
            os.environ,
            PATH=f"{self.root / 'bin'}{os.pathsep}{os.environ['PATH']}",
            FAKE_LIVE=str(self.live),
            GITHUB_REPOSITORY="progresshans/powerlens",
        )
        return subprocess.run(
            [str(SCRIPT_DIR / "prepare_notes_update.sh"), version or self.version, str(self.output)],
            env=environment, capture_output=True, text=True,
        )

    def test_prepares_the_site_and_the_release_page(self):
        result = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        notes = (self.output / "update-notes.md").read_text(encoding="utf-8")
        pages = self.output / "pages"
        self.assertEqual(
            (pages / "appcast.xml").read_text(encoding="utf-8"),
            feed(item(self.version, notes)),
        )
        for name in ("appcast.xml", "appcast-alpha.xml"):
            self.assertEqual((self.output / "live" / name).read_bytes(), (self.live / name).read_bytes())
        self.assertEqual((pages / "appcast-alpha.xml").read_bytes(), (self.live / "appcast-alpha.xml").read_bytes())
        self.assertTrue((pages / "README.md").is_file())
        body = (self.output / "release-body.md").read_text(encoding="utf-8")
        self.assertTrue(body.startswith(f"# PowerLens {self.version}\n"))
        self.assertTrue(body.endswith("\n\n" + self.MARKERS))

    def test_stops_when_something_is_missing(self):
        def without_markers():
            (self.live / "body.md").write_text("# Old\n", encoding="utf-8")

        def without_alpha_feed():
            (self.live / "appcast-alpha.xml").unlink()

        for name, change, version in (
            ("another version is live", lambda: self.write_feeds("0.0.1"), None),
            ("no provenance markers", without_markers, None),
            ("a feed cannot be read", without_alpha_feed, None),
            ("an alpha version", lambda: None, "0.9.8-alpha.1"),
        ):
            with self.subTest(name):
                self.setUp()
                change()
                self.assertNotEqual(self.prepare(version).returncode, 0)


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        self.workflow = (WORKFLOWS / "update-release-notes.yml").read_text(encoding="utf-8")
        self.jobs = dict(re.findall(r"^  (\w+):\n(.*?)(?=^  \w+:\n|\Z)", self.workflow.split("\njobs:\n")[1], re.M | re.S))

    def test_only_an_approved_manual_run_can_publish(self):
        self.assertRegex(self.workflow, r"\non:\n  workflow_dispatch:\n")
        self.assertNotRegex(self.workflow, r"\n  (push|pull_request|schedule|workflow_run):")
        self.assertIn("    needs: prepare\n", self.jobs["approve"])
        self.assertIn("    environment: release-approval\n", self.jobs["approve"])
        self.assertIn("    needs: approve\n", self.jobs["publish"])
        for name, job in self.jobs.items():
            self.assertEqual(": write\n" in job, name == "publish", name)

    def test_publishing_waits_for_a_running_release(self):
        group = "    concurrency:\n      group: publish-release\n"
        self.assertIn(group, self.jobs["publish"])
        self.assertIn(group, (WORKFLOWS / "release.yml").read_text(encoding="utf-8"))

    def test_actions_use_the_same_versions_as_the_release_workflow(self):
        release = (WORKFLOWS / "release.yml").read_text(encoding="utf-8")
        actions = re.findall(r"uses: (\S+ # v\S+)", self.workflow)
        self.assertEqual(len(actions), self.workflow.count("uses: "))
        for action in actions:
            self.assertIn(action, release)


if __name__ == "__main__":
    unittest.main()
