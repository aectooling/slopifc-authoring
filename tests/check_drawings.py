"""Test plotted annotations on synthetic drawing sheets."""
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

    def test_portrait_and_large_landscape_fields(self):
        for width, height in [(210, 297), (1189, 841), (914.4, 609.6)]:
            self.page = self.page.parent.new_page(width=width*MM, height=height*MM)
            self.label(width - 42, height - 67, "In field")
            self.label(width - 42, height - 40, "Title")
            self.label(width - 16, 50, "X")
            self.assertEqual(list(check(self.page)), [])
            issues = list(check(self.page, source=True))
            self.assertEqual(len(issues), 2)
            self.assertIn("Title", issues[0])
            self.assertIn("'X'", issues[1])

    def test_reject_rotated_cropped_or_nonstandard_media(self):
        self.page.set_rotation(90)
        self.assertIn("unrotated", next(check(self.page)))
        self.page.set_rotation(0)
        self.page.set_cropbox(pdf.Rect(0, 0, 297*MM, 210*MM))
        self.assertIn("uncropped", next(check(self.page)))
        self.page = self.page.parent.new_page(width=330*MM, height=220*MM)
        self.assertIn("standard sheet", next(check(self.page)))


if __name__ == "__main__":
    unittest.main()
