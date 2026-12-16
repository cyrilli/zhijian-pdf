"""Exercise strict Inter replacements against a built app, using only synthetic PDFs.

Run with python3 -B Tests/test_inter_app.py --app '/path/to/editor.app'
The test environment needs PyMuPDF and fontTools.
"""

import argparse
import io
import json
import subprocess
import tempfile
from pathlib import Path

import pymupdf as pdf
from fontTools import subset
from fontTools.ttLib import TTFont


# Each row has a different origin and size so copying a style across lines fails.
ROWS = (
    ("Inter-Regular", 13.75, (54, 93), "ZX / Paper 01"),
    ("Inter-Bold", 16.5, (67, 131), "ZX / Paper 02"),
    ("Inter-Italic", 14, (58, 169), "ZX / Paper 03"),
)
FIND, NEW, UNSUPPORTED = "ZX", "qH", "纸"


def make_fixture(fonts, source, reference):
    """Embed true subsets in the input, full original faces in the visual oracle."""
    with pdf.open() as doc, pdf.open() as full:
        page = doc.new_page(width=400, height=240)
        target = full.new_page(width=400, height=240)
        for index, (name, size, origin, text) in enumerate(ROWS):
            data = (fonts / (name + ".ttf")).read_bytes()
            with TTFont(io.BytesIO(data)) as font:
                cmap = font.getBestCmap()
                assert all(ord(c) in cmap for c in NEW) and ord(UNSUPPORTED) not in cmap
                keep = subset.Subsetter()
                keep.populate(text=text)
                keep.subset(font)
                out = io.BytesIO()
                font.save(out)
            key = f"F{index}"
            page.insert_font(fontname=key, fontbuffer=out.getvalue())
            target.insert_font(fontname=key, fontbuffer=data)
            style = dict(fontname=key, fontsize=size, color=(0.1, 0.2, 0.4))
            page.insert_text(origin, text, **style)
            target.insert_text(origin, text.replace(FIND, NEW), **style)
        doc.save(source, deflate=True)
        full.save(reference, deflate=True)

    with pdf.open(source) as doc:
        faces = doc[0].get_fonts()
        assert len(faces) == len(ROWS)
        for xref, *_ in faces:
            face = pdf.Font(fontbuffer=doc.extract_font(xref)[3])
            assert all(face.has_glyph(ord(c)) for c in FIND), face.name
            assert not any(face.has_glyph(ord(c)) for c in NEW), face.name


def call(helper, src, **request):
    original = src.read_bytes()
    run = subprocess.run([str(helper)], input=json.dumps(dict(request, src=str(src))).encode(),
                         capture_output=True, timeout=90)
    assert src.read_bytes() == original, "The source PDF was modified"
    assert run.returncode == 0, (run.stdout, run.stderr)
    return json.loads(run.stdout)


def check_output(path, reference):
    with pdf.open(path) as result, pdf.open(reference) as full:
        assert len(result) == 1
        page, expected = result[0], full[0]
        assert len(page.search_for(NEW)) == len(ROWS) and not page.search_for(FIND)
        spans = sorted((s for b in page.get_text("dict", flags=0)["blocks"]
                        for line in b["lines"] for s in line["spans"]),
                       key=lambda s: s["origin"][1])
        assert len(spans) == len(ROWS), spans
        for span, (name, size, origin, text) in zip(spans, ROWS):
            assert span["text"] == text.replace(FIND, NEW), span
            assert span["font"].split("+")[-1] == name, span
            assert span["size"] == size, span
            assert abs(pdf.Point(span["origin"]) - pdf.Point(origin)) < 0.02, span
            # A valid ToUnicode map alone can hide empty or .notdef outlines.
            # Compare the actual qH pixels to the corresponding full-font face.
            x, y = origin
            clip = pdf.Rect(x - 2, y - size, x + size * 1.45, y + size * 0.35)
            opts = dict(clip=clip, matrix=pdf.Matrix(4, 4), colorspace=pdf.csGRAY)
            actual = page.get_pixmap(**opts).samples
            wanted = expected.get_pixmap(**opts).samples
            ink = sum(255 - v for v in wanted)
            assert ink > 0 and len(actual) == len(wanted)
            difference = sum(abs(a - b) for a, b in zip(actual, wanted)) / ink
            assert difference < 0.12, (name, "qH glyph image mismatch", difference)


def verify_bundle(app):
    folder = app.resolve() / "Contents" / "Resources" / "helper"
    helper = folder / "pdf-engine"
    if not helper.is_file():
        raise FileNotFoundError(helper)
    with tempfile.TemporaryDirectory(prefix="inter-app-") as tmp:
        root = Path(tmp).resolve()
        src, ref = root / "Inter subset.pdf", root / "Full reference.pdf"
        make_fixture(folder / "fonts" / "Inter", src, ref)
        info = call(helper, src, cmd="inspect", page=0)
        assert "lines" in info and len(info["lines"]) == len(ROWS), info
        lines = sorted(info["lines"], key=lambda item: item["y"])
        assert all(item.get("preserveByDefault") for item in lines), lines
        assert [item["text"] for item in lines] == [row[3] for row in ROWS]

        for command in ("render", "bulk"):
            for new in (NEW, UNSUPPORTED):
                out = root / f"{command}-{new}.pdf"
                if command == "render":
                    edits = [dict(item, page=0, mode="replace", font="auto",
                                  original=item["text"], text=item["text"].replace(FIND, new),
                                  preserveStyle=True, allowFallback=False) for item in lines]
                    request = dict(edits=edits)
                else:
                    request = dict(find=FIND, replacement=new, caseSensitive=True, allowFallback=False)
                reply = call(helper, src, cmd=command, dst=str(out), **request)
                if new == UNSUPPORTED:
                    assert reply.get("error") and not reply.get("ok"), reply
                    assert "Inter" in reply["error"] and UNSUPPORTED in reply["error"], reply
                    assert not out.exists(), "Unexpected fallback or partial output"
                    print(f"PASS {command}: unsupported glyph rejected without substitution")
                    continue
                assert reply.get("ok") and not reply.get("error"), reply
                if command == "bulk":
                    assert reply["count"] == len(ROWS) and reply["pages"] == [1], reply
                check_output(out, ref)
                print(f"PASS {command}: qH, Inter Regular/Bold/Italic, size, origin and outlines")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    verify_bundle(parser.parse_args().app)
