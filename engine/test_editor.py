"""Synthetic PDF regression tests. Run with python3 -B -m unittest discover -s engine."""
import json
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

import pymupdf as pdf

import editor


def area(page, text, **items):
    edit = dict(mode="add", page=page, text=text, size=18, font="auto",
                x=24, y=180, w=190, h=54, color="#1356CA", fill="#FFFFFF")
    edit.update(items)
    return edit


def replacement(page, line, text):
    return {**line, "mode": "replace", "page": page, "font": "auto",
            "original": line["text"], "text": text}


class EditorTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.src = str(Path(self.folder.name) / "待编辑 文档.pdf")
        self.dst = str(Path(self.folder.name) / "编辑结果.pdf")

    def inspect(self, page=0, result=False):
        return editor.run(dict(cmd="inspect", src=self.dst if result else self.src, page=page))

    def render(self, edits):
        self.assertEqual(editor.run(dict(cmd="render", src=self.src, dst=self.dst,
                                         edits=edits)), {"ok": True})

    def base(self, rotations=(0,)):
        with pdf.open() as doc:
            for rotation in rotations:
                page = doc.new_page(width=480, height=570)
                page.draw_rect(page.rect, color=None, fill=(.7, .8, .9))
                page.insert_text((65, 70), "需要修改", fontsize=18, fontname="china-s")
                page.insert_text((65, 88), "Unchanged row", fontsize=18)
                page.insert_text((65, 106), "Delete me", fontsize=18)
                page.insert_text((65, 124), "Do not remove", fontsize=18)
                page.insert_text((365, 190), "UPRIGHT", fontsize=18, rotate=90)
                page.set_cropbox(pdf.Rect(35, 25, 410, 495))
                page.set_rotation(rotation)
            doc.set_metadata(dict(title="回归样例"))
            doc.save(self.src)

    def test_native_text_delete_and_reopen(self):
        self.base((0, 0))
        before = Path(self.src).read_bytes()
        rows = self.inspect()["lines"]
        self.assertEqual(rows[0]["text"], "需要修改")
        self.render([replacement(0, rows[0], "修改成功"), replacement(0, rows[2], "")])
        self.assertEqual(before, Path(self.src).read_bytes())
        with pdf.open(self.dst) as doc:
            text = doc[0].get_text()
            self.assertNotIn("需要修改", text)
            self.assertNotIn("Delete me", text)
            self.assertIn("修改成功", text)
            self.assertIn("Unchanged row", text)
            self.assertIn("Do not remove", text)
            self.assertIn("需要修改", doc[1].get_text())
            self.assertEqual(doc.metadata["title"], "回归样例")
            self.assertLess(doc[0].get_pixmap().pixel(35, 80)[0], 210)
        row = next(r for r in self.inspect(result=True)["lines"] if r["text"] == "修改成功")
        new = self.dst + ".pdf"
        editor.run(dict(cmd="render", src=self.dst, dst=new, edits=[replacement(0, row, "再次修改")]))
        with pdf.open(new) as doc:
            self.assertIn("再次修改", doc[0].get_text())
            self.assertNotIn("修改成功", doc[0].get_text())

    def test_rotation_crop_and_multiline(self):
        self.base((0, 90, 180, 270))
        edits = []
        for i in range(4):
            info = self.inspect(i)
            self.assertEqual(info["width"], 470 if i % 2 else 375)
            self.assertEqual(info["height"], 375 if i % 2 else 470)
            vertical = next(r for r in info["lines"] if r["text"] == "UPRIGHT")
            self.assertEqual(vertical["directionAngle"], (90 - 90 * i) % 360)
            self.assertEqual(info["lines"][0]["directionAngle"], (-90 * i) % 360)
            edits.append(replacement(i, vertical, "UPWARD"))
            edits.append(area(i, "中英 Mixed\nNext", x=175, w=68, size=35))
        self.render(edits)
        for i in range(4):
            rows = self.inspect(i, True)["lines"]
            texts = {r["text"] for r in rows}
            self.assertIn("UPWARD", texts)
            self.assertNotIn("UPRIGHT", texts)
            self.assertIn("Next", texts)
            line = next(r for r in rows if r["text"] == "中英 Mixed")
            self.assertAlmostEqual(line["x"], 175, places=2)
            self.assertLessEqual(line["w"], 68.1)
            self.assertLess(line["size"], 35)
            self.assertEqual(line["color"], "#1356CA")
            if i == 0:
                top = line["y"]
            self.assertAlmostEqual(line["y"], top, places=2)

    def test_scan_and_invisible_ocr(self):
        with pdf.open() as src:
            page = src.new_page(width=300, height=200)
            page.draw_rect(page.rect, color=None, fill=(.73, .83, .92))
            page.insert_text((20, 90), "需要替换", fontsize=22, fontname="china-s")
            image = page.get_pixmap(matrix=pdf.Matrix(2, 2))
        with pdf.open() as doc:
            page = doc.new_page(width=300, height=200)
            page.insert_image(page.rect, pixmap=image)
            page.insert_text((20, 90), "Hidden", fontsize=18, render_mode=3)
            doc.save(self.src)
        self.assertEqual(self.inspect()["lines"], [])
        self.render([area(0, "替换成功", mode="cover", x=15, y=64, w=114, h=31, fill="#BAD4EB")])
        with pdf.open(self.dst) as doc:
            page = doc[0]
            self.assertNotIn("Hidden", page.get_text())
            self.assertIn("替换成功", page.get_text())
            image = pdf.Pixmap(doc, page.get_images()[0][0])
            self.assertEqual(image.pixel(100, 150), (255, 255, 255))
            self.assertNotEqual(image.pixel(280, 150), (255, 255, 255))
            self.assertAlmostEqual(page.get_pixmap().pixel(120, 70)[0], 186, delta=2)

    def test_background_image_and_vector_graphics(self):
        pixmap = pdf.Pixmap(pdf.csRGB, pdf.IRect(0, 0, 240, 160), False)
        pixmap.clear_with(142)
        with pdf.open() as doc:
            page = doc.new_page(width=240, height=160)
            page.insert_image(page.rect, pixmap=pixmap)
            page.draw_line((15, 70), (220, 70), color=(1, 0, 0))
            page.insert_text((30, 75), "Change", fontsize=18)
            doc.save(self.src)
        self.render([replacement(0, self.inspect()["lines"][0], "Done")])
        with pdf.open(self.dst) as doc:
            page = doc[0]
            self.assertEqual(pdf.Pixmap(doc, page.get_images()[0][0]).pixel(40, 70), (142,) * 3)
            self.assertEqual(len(page.get_drawings()), 1)

    def test_preserve_mixed_style_label(self):
        with pdf.open() as doc:
            page = doc.new_page(width=350, height=240)
            page.insert_text((30, 50), "Plan: ", fontname="hebo", fontsize=20, color=(1, 0, 0))
            x = 30 + pdf.Font("hebo").text_length("Plan: ", 20)
            page.insert_text((x, 50), "12345", fontsize=20, color=(0, 0, 1))
            doc.save(self.src)
        self.render([replacement(0, self.inspect()["lines"][0], "Plan: 8765")])
        with pdf.open(self.dst) as doc:
            page = doc[0]
            self.assertEqual(page.get_text().strip(), "Plan: 8765")
            spans = page.get_text("dict")["blocks"][0]["lines"][0]["spans"]
            self.assertEqual([s["color"] for s in spans], [0xFF0000, 0x0000FF])
            self.assertTrue(spans[0]["flags"] & 16)
            self.assertFalse(spans[1]["flags"] & 16)

    def test_pending_redactions_are_never_applied_by_accident(self):
        with pdf.open() as doc:
            page = doc.new_page()
            page.insert_text((30, 55), "Original text", fontsize=20)
            page.add_redact_annot(pdf.Rect(30, 100, 80, 140))
            doc.save(self.src)
        before = Path(self.src).read_bytes()
        with self.assertRaisesRegex(editor.EditError, "涂黑"):
            self.render([replacement(0, self.inspect()["lines"][0], "Updated text")])
        self.assertEqual(before, Path(self.src).read_bytes())
        self.assertFalse(Path(self.dst).exists())

    def test_stale_selection_and_source_protection(self):
        self.base()
        before = Path(self.src).read_bytes()
        line = self.inspect()["lines"][0]
        edit = replacement(0, line, "新文字")
        with self.assertRaises(editor.EditError):
            self.render([{**edit, "original": "不存在"}])
        with self.assertRaises(editor.EditError):
            editor.run(dict(cmd="render", src=self.src, dst=self.src, edits=[edit]))
        self.assertEqual(Path(self.src).read_bytes(), before)
        self.assertFalse(Path(self.dst).exists())

    def strict(self, edits):
        for i, edit in enumerate(edits):
            edit.update(preserveStyle=True, id=str(i), batchRow=i + 1)
        return editor.run(dict(cmd="render", src=self.src, dst=self.dst, edits=edits))

    def test_batch_base_fonts_colours_origins_and_widths(self):
        fonts = ["helv", "hebo", "heit", "hebi", "tiro", "tibo", "tiit", "tibi",
                 "cour", "cobo", "coit", "cobi", "china-s"]
        with pdf.open() as doc:
            page = doc.new_page(width=385, height=510)
            for i, name in enumerate(fonts):
                page.insert_text((30 + i, 42 + i * 34), "中文" if name == "china-s" else "A",
                                 fontname=name, fontsize=11.5 + i / 2, color=(1, .5, .4))
            page.insert_text((22, 486), "Unaffected", fontsize=17)
            doc.save(self.src)
        original = self.inspect()["lines"]
        edits = [replacement(0, old, "中文替换" if old["font"] == "Heiti" else "Longer 2026")
                 for old in original[:-1]]
        for edit in edits:
            # Even a stale UI field must not override original styling.
            edit.update(size=6, font="mono", color="#112233")
        edits.append(replacement(0, original[-1], "Unaffected"))
        outcome = self.strict(edits)
        actual = sorted(self.inspect(result=True)["lines"], key=lambda l: l["y"])
        self.assertEqual(len(actual), len(original))
        for i, (before, after) in enumerate(zip(original, actual)):
            self.assertEqual(after["text"], edits[i]["text"])
            for key in ["color", "font", "size"]:
                self.assertEqual(after[key], before[key])
            for key in ["x", "y", "h"]:
                self.assertAlmostEqual(after[key], before[key], places=3)
            self.assertAlmostEqual(outcome["widths"][str(i)], after["w"], places=2)
        self.assertEqual(original[-1], actual[-1])

    def test_batch_neighbour_and_page_edge(self):
        with pdf.open() as doc:
            p = doc.new_page(width=300, height=180)
            p.insert_text((20, 45), "AB", fontsize=15)
            p.insert_text((130, 45), "Next cell", fontsize=15)
            p.insert_text((225, 85), "CD", fontsize=15)
            doc.save(self.src)
        rows = {r["text"]: r for r in self.inspect()["lines"]}
        edits = [replacement(0, rows["CD"], "EF"), replacement(0, rows["AB"], "W" * 9)]
        with self.assertRaisesRegex(editor.EditError, "第 2 行.*宽度不足"):
            self.strict(edits)
        self.assertFalse(Path(self.dst).exists())
        with self.assertRaisesRegex(editor.EditError, "宽度不足"):
            self.strict([dict(replacement(0, rows["CD"], "W" * 12), allowFallback=True)])
        self.assertFalse(Path(self.dst).exists())
        self.strict([replacement(0, rows["AB"], "W" * 6)])
        self.assertIn("Next cell", [r["text"] for r in self.inspect(result=True)["lines"]])

    def test_batch_line_count_and_font_consent(self):
        self.base()
        rows = self.inspect()["lines"]
        with self.assertRaisesRegex(editor.EditError, "行数不足"):
            self.strict([replacement(0, rows[0], "第一行\n第二行")])
        with self.assertRaisesRegex(editor.EditError, "第 2 行.*Helvetica.*中文.*允许替代字体"):
            self.strict([replacement(0, rows[0], "新的文字"),
                         replacement(0, rows[1], "中文")])
        self.assertFalse(Path(self.dst).exists())
        self.strict([dict(replacement(0, rows[1], "中文新增"), allowFallback=True)])
        actual = next(r for r in self.inspect(result=True)["lines"] if r["text"] == "中文新增")
        self.assertEqual(actual["size"], rows[1]["size"])
        self.assertEqual(actual["x"], rows[1]["x"])

    def test_batch_scan_cover_never_shrinks(self):
        with pdf.open() as doc:
            doc.new_page()
            doc.save(self.src)
        edit = area(0, "中文", mode="cover", x=15, y=38, w=48, h=21, size=20)
        with self.assertRaisesRegex(editor.EditError, "扫描页"):
            self.strict([edit])
        edit.update(allowFallback=True)
        with self.assertRaisesRegex(editor.EditError, "宽度不足"):
            self.strict([dict(edit, text="文字太长")])
        result = self.strict([edit])
        self.assertAlmostEqual(result["widths"]["0"], 40)
        self.assertEqual(self.inspect(result=True)["lines"][0]["size"], 20)

    @unittest.skipUnless(Path("/System/Library/Fonts/Supplemental/Arial.ttf").exists(),
                         "Requires macOS Arial")
    def test_batch_embedded_subset_and_exact_mac_face(self):
        with pdf.open() as doc:
            p = doc.new_page(width=360, height=180)
            p.insert_text((50, 50), "2024", fontsize=17, fontname="Original",
                          fontfile="/System/Library/Fonts/Supplemental/Arial.ttf")
            p.insert_text((50, 100), "2024", fontsize=17, fontname="Original")
            doc.subset_fonts()
            doc.save(self.src, deflate=True, garbage=3)
        rows = self.inspect()["lines"]
        # A ToUnicode entry for "6" survives, but the subset's actual
        # outline is absent. Simulate a machine without matching Arial.
        with patch("editor.installed_face", return_value=None):
            with self.assertRaisesRegex(editor.EditError, "ArialMT.*6.*允许替代字体"):
                self.strict([replacement(0, rows[0], "2026")])
            self.assertFalse(Path(self.dst).exists())
            self.strict([dict(replacement(0, rows[0], "2026"), allowFallback=True)])
            with pdf.open(self.dst) as result:
                spans = [s for s in result[0].get_texttrace() if s["chars"][0][2][1] == 50]
                self.assertEqual(spans[0]["font"], "ArialMT")
                self.assertEqual(len(spans[0]["chars"]), 3)
                self.assertTrue(all(s["size"] == 17 for s in spans))
        self.strict([replacement(0, rows[0], "2420"), replacement(0, rows[1], "2026")])
        out = sorted(self.inspect(result=True)["lines"], key=lambda l: l["y"])
        self.assertEqual([r["text"] for r in out], ["2420", "2026"])
        for i, row in enumerate(out):
            self.assertEqual(row["font"], "ArialMT")
            self.assertEqual(row["size"], 17)
            self.assertEqual(row["x"], rows[i]["x"])
            self.assertAlmostEqual(row["y"], rows[i]["y"], places=3)

    def bulk(self, find, replacement, *, sensitive=True, allow=False, dst=None):
        return editor.run(dict(cmd="bulk", src=self.src, dst=dst or self.dst,
                               find=find, replacement=replacement, caseSensitive=sensitive,
                               allowFallback=allow))

    def test_bulk_multiple_pages_literal_matches_and_skip_scan(self):
        with pdf.open() as doc:
            p = doc.new_page()
            p.insert_text((30, 60), "ID[1]+ id[1]+ ID[1]+", fontsize=18, fontname="hebo")
            p.insert_text((30, 99), "aaaaa", fontsize=18)
            p = doc.new_page()
            p.insert_text((30, 60), "ID[1]+", fontsize=18, render_mode=3)
            p = doc.new_page()
            p.insert_text((30, 60), "ID[1]+", fontsize=18, fontname="tiit")
            p.set_rotation(90)
            doc.save(self.src)
        source = Path(self.src).read_bytes()
        result = self.bulk("ID[1]+", r"Q\1", sensitive=False)
        self.assertEqual(result, dict(ok=True, count=4, pages=[1, 3], pageCount=3,
                                      skippedPages=[2]))
        with pdf.open(self.dst) as doc:
            self.assertIn(r"Q\1 Q\1 Q\1", doc[0].get_text())
            self.assertIn("ID[1]+", doc[1].get_text())
            self.assertIn(r"Q\1", doc[2].get_text())
        result = self.bulk("ID[1]+", "")
        self.assertEqual(result["count"], 3)
        with pdf.open(self.dst) as doc:
            self.assertIn("id[1]+", doc[0].get_text())
            self.assertNotIn("ID[1]+", doc[0].get_text())
        self.assertEqual(self.bulk("aa", "b")["count"], 2)
        with pdf.open(self.dst) as doc:
            self.assertIn("bba", doc[0].get_text())
        self.assertEqual(source, Path(self.src).read_bytes())

    def test_bulk_paragraph_column_order_and_deletion(self):
        with pdf.open() as doc:
            page = doc.new_page()
            # Interleave unrelated lines from the right-hand column.
            for pos, text in [((30, 30), "    Project   "), ((300, 30), "Do not touch"),
                              ((30, 55), "Stage one"), ((300, 55), "Project"),
                              ((30, 80), "Project"), ((300, 80), "Other text"),
                              ((30, 105), "Not adjacent"), ((30, 130), "Stage one")]:
                page.insert_text(pos, text, fontname="cour", fontsize=14)
            page = doc.new_page()
            page.insert_text((30, 30), "Project")
            page.insert_text((300, 55), "Stage one")
            page = doc.new_page()
            page.insert_text((30, 30), "PROJECT", fontname="tiro", fontsize=14)
            page.insert_text((30, 55), "Stage one", fontname="tiro", fontsize=14)
            page.set_rotation(270)
            doc.save(self.src)
        status = self.bulk(" Project \r\nStage one\r\n", "Design\r\nApproved\r\n", sensitive=False)
        self.assertEqual(status, dict(ok=True, count=2, pages=[1, 3], pageCount=3, skippedPages=[]))
        with pdf.open(self.dst) as doc:
            self.assertEqual(doc[0].get_text().count("Project"), 2)
            self.assertEqual(doc[0].get_text().count("Stage one"), 1)
            self.assertIn("Design", doc[0].get_text())
            self.assertIn("Project", doc[1].get_text())
            self.assertIn("Approved", doc[2].get_text())
        status = self.bulk("Project\nStage one", "")
        self.assertEqual(status["count"], 1)
        with pdf.open(self.dst) as doc:
            self.assertEqual(doc[0].get_text().count("Project"), 2)
            self.assertIn("Stage one", doc[2].get_text())

    def test_bulk_failure_reports_all_hits_and_writes_nothing(self):
        with pdf.open() as doc:
            for x in (20, 252, 20):
                page = doc.new_page(width=300, height=210)
                page.insert_text((x, 50), "ID", fontsize=18)
            doc.save(self.src)
        before = Path(self.src).read_bytes()
        status = self.bulk("ID", "Updated value")
        self.assertFalse(status["ok"])
        self.assertEqual(status["count"], 3)
        self.assertEqual(status["pages"], [1, 2, 3])
        self.assertRegex(status["error"], "第 2 页.*宽度不足")
        self.assertFalse(Path(self.dst).exists())
        self.assertFalse(self.bulk("ID", "甲")["ok"])
        self.assertFalse(self.bulk("ID", "ZZ", dst=self.src)["ok"])
        self.assertEqual(self.bulk("Not present", "Text")["count"], 0)
        self.assertFalse(self.bulk("a\nb", "one line")["ok"])
        self.assertFalse(self.bulk("", "x")["ok"])
        self.assertFalse(Path(self.dst).exists())
        self.assertTrue(self.bulk("ID", "甲", allow=True)["ok"])
        self.assertEqual(Path(self.src).read_bytes(), before)

    def test_bulk_repeat_across_font_runs(self):
        with pdf.open() as doc:
            page = doc.new_page()
            page.insert_text((30, 60), "Sale ", fontsize=18, fontname="hebo", color=(1, 0, 0))
            x = 30 + pdf.Font("hebo").text_length("Sale ", 18)
            page.insert_text((x, 60), "Sale", fontsize=18, fontname="tiit", color=(0, 0, 1))
            doc.save(self.src)
        result = self.bulk("Sale", "A")
        self.assertEqual(result["count"], 2)
        with pdf.open(self.dst) as doc:
            traces = doc[0].get_texttrace()
            self.assertEqual([s["font"] for s in traces], ["Helvetica-Bold", "Times-Italic"])
            self.assertEqual([s["color"] for s in traces], [(1, 0, 0), (0, 0, 1)])
            self.assertTrue(all(s["size"] == 18 for s in traces))

    def test_cli_errors(self):
        Path(self.src).write_bytes(b"not pdf")
        request = json.dumps(dict(cmd="inspect", page=0, src=self.src)).encode()
        reply = subprocess.run([sys.executable, "-B", editor.__file__], input=request,
                               capture_output=True, check=True)
        self.assertIn("error", json.loads(reply.stdout))


if __name__ == "__main__":
    unittest.main()
