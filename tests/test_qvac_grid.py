import pathlib
import shutil
import subprocess
import unittest


# The qvac-grid port's checker is a Node module, so its tests use node:test.
TESTS = pathlib.Path(__file__).resolve().parent / "qvac-grid"


@unittest.skipUnless(shutil.which("node") and shutil.which("cmake"), "Node.js and CMake required")
class GridPortTests(unittest.TestCase):
    def test_port_scripts(self):
        files = sorted(str(path) for path in TESTS.glob("*.test.mjs"))
        self.assertTrue(files, "no qvac-grid tests found")
        result = subprocess.run(["node", "--test", *files], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout[-4000:] + result.stderr[-2000:])


if __name__ == "__main__":
    unittest.main()
