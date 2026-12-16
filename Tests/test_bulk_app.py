"""Generate fictional PDFs or test the bundled helper's bulk text replacement.

python3 -B Tests/test_bulk_app.py --make-fixtures /private/tmp/zj-batch/bulk
python3 -B Tests/test_bulk_app.py --app '/absolute/path/to/editor.app'
"""

import argparse
import hashlib
import io
import json
import subprocess
import tempfile
from contextlib import redirect_stdout
from pathlib import Path

import pymupdf as pdf

if __package__:
    from .make_address import ADDRESS, make_address
else:
    from make_address import ADDRESS, make_address


NEW = (
    "Blue Kite Studio",
    "Mail Room 12",
    "85 Lantern Lane",
    "Skyford, ZZ 00001",
    "Sample Isles",
)
# Source path, total pages, expected matches (one per page), image-only pages.
CASES = (
    ("north/delivery.pdf", 2, [1, 2], []),
    ("south/delivery.pdf", 1, [1], []),
    ("express.pdf", 1, [1], []),
    ("unrelated.pdf", 1, [], []),
    ("scan.pdf", 1, [], [1]),
)


def make_fixtures(folder):
    """Return a set of files with four editable address blocks in total."""
    paths = {name: folder / name for name, *_ in CASES}
    for path in paths.values():
        path.parent.mkdir(parents=True, exist_ok=True)
    with redirect_stdout(io.StringIO()):
        make_address(paths["south/delivery.pdf"])
    with pdf.open(paths["south/delivery.pdf"]) as source:
        # Reuse the same block on both pages, and give each page a distinct
        # footer so an accidental page reorder can be detected.
        for filename, count, location in (
            ("north/delivery.pdf", 2, "Northern route"),
            ("express.pdf", 1, "Express route"),
        ):
            with pdf.open() as doc:
                for index in range(count):
                    doc.insert_pdf(source)
                    doc[index].insert_text((54, 740), f"{location} / {index + 1}",
                                           fontname="helv", fontsize=10)
                doc.save(paths[filename], garbage=4, deflate=True)
        with pdf.open() as doc:
            page = doc.new_page(width=612, height=792)
            page.insert_text((54, 80), "Packing list", fontname="helv", fontsize=25)
            page.insert_text((54, 130), "Three rolls of tracing paper",
                             fontname="helv", fontsize=13)
            doc.save(paths["unrelated.pdf"], deflate=True)
        with pdf.open() as doc:
            page = doc.new_page(width=612, height=792)
            pixels = source[0].get_pixmap(matrix=pdf.Matrix(2, 2), alpha=False)
            page.insert_image(page.rect, pixmap=pixels)
            doc.save(paths["scan.pdf"], deflate=True)

    for name, count, matches, skipped in CASES:
        with pdf.open(paths[name]) as doc:
            assert len(doc) == count
            native = [page.get_text() for page in doc]
            assert [i for i, t in enumerate(native, 1) if "\n".join(ADDRESS) in t] == matches
            assert [i for i, t in enumerate(native, 1) if not t.strip()] == skipped
    return paths


def fingerprint(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def rows(page):
    result = []
    for block in page.get_text("dict", flags=0)["blocks"]:
        for line in block.get("lines", []):
            spans = line["spans"]
            first = spans[0]
            text = "".join(span["text"] for span in spans)
            style = (first["font"], round(first["size"], 3), first["color"])
            for span in spans:
                assert (span["font"], round(span["size"], 3), span["color"]) == style, text
            x, y = first["origin"]
            result.append((y, x, text, style))
    return sorted(result, key=lambda row: (round(row[0], 2), row[1]))


def compare_pages(source, result, replacements):
    """Compare entire pages by visible line, independent of PDF draw order."""
    with pdf.open(source) as before, pdf.open(result) as after:
        assert len(before) == len(after)
        for old_page, new_page in zip(before, after):
            assert old_page.rect == new_page.rect
            old_rows, new_rows = rows(old_page), rows(new_page)
            assert len(old_rows) == len(new_rows), (old_rows, new_rows)
            for old, new in zip(old_rows, new_rows):
                y, x, text, style = old
                new_y, new_x, actual, new_style = new
                expected = replacements.get(text, text)
                assert actual == expected, (result, new_page.number, expected, actual)
                assert style == new_style, (expected, style, new_style)
                assert abs(x - new_x) < 0.02 and abs(y - new_y) < 0.02, (old, new)


def check(engine, source, target, find, replacement, *, sensitive=True,
          count=0, pages=(), skipped=(), replacements=None):
    payload = {
        "cmd": "bulk", "src": str(source), "dst": str(target),
        "find": find, "replacement": replacement, "caseSensitive": sensitive,
        "allowFallback": False,
    }
    assert not target.exists()
    original = fingerprint(source)
    try:
        process = subprocess.run([str(engine)], input=json.dumps(payload).encode(),
                                 capture_output=True, timeout=90)
    finally:
        assert fingerprint(source) == original, f"Original changed: {source}"
    assert process.returncode == 0, (process.stdout, process.stderr)
    answer = json.loads(process.stdout)
    assert answer.get("ok") is True and not answer.get("error"), (payload, answer)
    with pdf.open(source) as doc:
        expected = {"count": count, "pages": list(pages), "pageCount": len(doc),
                    "skippedPages": list(skipped)}
    assert all(answer.get(k) == v for k, v in expected.items()), (source, expected, answer)
    assert target.is_file() == bool(count), (target, answer)
    if count:
        compare_pages(source, target, replacements)
    print(f"PASS {target.stem}: {count} match(es), pages {list(pages)}, skipped {list(skipped)}")


def verify_bundle(app):
    engine = app.resolve() / "Contents" / "Resources" / "helper" / "pdf-engine"
    if not engine.is_file():
        raise FileNotFoundError(engine)
    with tempfile.TemporaryDirectory(prefix="paper-bulk-") as tmp:
        work = Path(tmp).resolve()
        paths = make_fixtures(work / "input files")
        originals = {p: fingerprint(p) for p in paths.values()}
        for i, (name, _, pages, skipped) in enumerate(CASES):
            check(engine, paths[name], work / f"block-{i}.pdf",
                  "\n".join(ADDRESS), "\n".join(NEW),
                  count=len(pages), pages=pages, skipped=skipped,
                  replacements=dict(zip(ADDRESS, NEW)))

        source = paths["south/delivery.pdf"]
        # Substring search preserves the rest of a line; no regex or fuzzy joining.
        check(engine, source, work / "sensitive.pdf", "lanTern", "Ribbon")
        check(engine, source, work / "insensitive.pdf", "lanTern", "Ribbon",
              sensitive=False, count=1, pages=[1],
              replacements={ADDRESS[2]: "42 Paper Ribbon Walk"})
        check(engine, source, work / "literal.pdf", "Paper.Lantern", "Ribbon")
        check(engine, source, work / "not-contiguous.pdf",
              ADDRESS[0] + "\n" + ADDRESS[2], NEW[0] + "\n" + NEW[2])
        # One line may contain several hits. The page number should appear once.
        with pdf.open(source) as doc:
            all_lines = doc[0].get_text().splitlines()
        check(engine, source, work / "repeated.pdf", "o", "u",
              count=sum(t.count("o") for t in all_lines), pages=[1],
              replacements={t: t.replace("o", "u") for t in all_lines})
        assert originals == {p: fingerprint(p) for p in paths.values()}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--make-fixtures", type=Path, metavar="DIR")
    group.add_argument("--app", type=Path, metavar="APP")
    args = parser.parse_args()
    if args.make_fixtures:
        for item in make_fixtures(args.make_fixtures.resolve()).values():
            print(item)
        print("\nFind:", *ADDRESS, "\nReplace:", *NEW, sep="\n")
    else:
        verify_bundle(args.app)
