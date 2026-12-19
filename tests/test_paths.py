import configparser
import re
import subprocess
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class PathTests(unittest.TestCase):
    @unittest.skipUnless((ROOT / ".git").exists(), "Requires a Git checkout")
    def test_tracked_paths_and_submodule_mounts(self):
        entries = subprocess.check_output(["git", "ls-files", "--stage", "-z"], cwd=ROOT, text=True)
        mounts = set()
        for entry in entries.rstrip("\0").split("\0"):
            metadata, path = entry.split("\t", 1)
            self.assertNotIn("-", path)
            if metadata.startswith("160000 "):
                mounts.add(path)
        modules = configparser.ConfigParser()
        modules.read(ROOT / ".gitmodules")
        self.assertEqual(mounts, {modules[s]["path"] for s in modules.sections()})

    def test_relative_doc_links(self):
        for doc in [*ROOT.glob("*.md"), *ROOT.glob("docs/*.md"), *ROOT.glob("version_support/*/*.md")]:
            for link in re.findall(r"\]\((\.[^)#]+)", doc.read_text()):
                self.assertTrue((doc.parent / link).exists(), f"{doc.name} links to {link}")
