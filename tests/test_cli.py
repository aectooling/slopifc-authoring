import json
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

from slopifc_authoring.cli import main

EXAMPLES = Path(__file__).resolve().parents[1] / "examples"


class CommandTests(unittest.TestCase):
    def example(self, name, status=0):
        output = StringIO()
        with redirect_stdout(output):
            self.assertEqual(main([name, str(EXAMPLES / f"{name}.json")]), status)
        return json.loads(output.getvalue())

    def test_example_requests(self):
        self.assertEqual(self.example("ramp")["length"], 11.5)
        self.assertEqual(self.example("stair")["flights"][0]["risers"], 8)
        self.assertEqual(len(self.example("joists")["runs"]), 10)
        self.assertAlmostEqual(sum(c["area"] for c in self.example("grid")["cells"]), 25)
        self.assertEqual(len(self.example("preview")["changed"]), 4)
        self.assertIn("grid", self.example("impact", status=1)["blocked"])

    def test_stdin_conflict(self):
        request = json.loads((EXAMPLES / "preview.json").read_text())
        request["keys"] = ["east-01"]
        output = StringIO()
        with patch("sys.stdin", StringIO(json.dumps(request))), redirect_stdout(output):
            self.assertEqual(main(["preview"]), 1)
        self.assertIsNone(json.loads(output.getvalue())["next"])

    def test_invalid_request(self):
        for source in ("[]", '{"rise":1,"rise":2}', '{"rise":NaN}', "{}"):
            with patch("sys.stdin", StringIO(source)), redirect_stderr(StringIO()):
                with self.assertRaises(SystemExit) as caught:
                    main(["ramp"])
                self.assertEqual(caught.exception.code, 2)
