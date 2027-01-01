"""Test plotted annotations on synthetic A1 sheets."""
from pathlib import Path
import sys
import unittest

import pymupdf as pdf

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.check_drawings import check, MM


class LabelsTest(unittest.TestCase):
    def setUp(self):
        doc = pdf.open()
        self.addCleanup(doc.close)
        self.page = doc.new_page(width=841*MM, height=594*MM)

    def label(self, x, y, text="Label", size=3, rotate=0):
        self.page.insert_text((x*MM, y*MM), text, fontsize=size*MM, rotate=rotate)

    def test_adjacent_notes_and_dimension(self):
        self.label(25, 30)
        self.label(25, 34)
        self.label(60, 55, rotate=90)
        self.assertEqual(list(check(self.page, source=True)), [])

    def test_detect_intersection(self):
        self.label(90, 100, "Service zone")
        self.label(95, 105, "Column", rotate=90)
        self.assertIn("possible overlap", " ".join(check(self.page)))

    def test_review_markup(self):
        self.label(30, 50)
        self.page.add_freetext_annot((200, 300, 450, 350), "HOLD")
        self.assertIn("review annotations", " ".join(check(self.page)))

    def test_reserved_title_and_small_text(self):
        self.label(100, 550)
        self.label(120, 550, size=2)
        self.assertEqual(len(list(check(self.page))), 1)
        flags = list(check(self.page, source=True))
        self.assertEqual(sum("outside field" in f for f in flags), 2)
        self.assertIn("small type", " ".join(flags))


if __name__ == "__main__":
    unittest.main()
