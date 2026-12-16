"""Create a synthetic text-layer PDF for testing rectangular address edits."""

import argparse
from pathlib import Path

import pymupdf as pdf


ADDRESS = (
    "Quill & Comet Workshop",
    "Dispatch Room 07",
    "42 Paper Lantern Walk",
    "Cloudmere, ZZ 00000",
    "Exampleland",
)
HEADING = "Delivery details"
REFERENCE = "Reference  /  DEMO-042"
NOTE = "Please leave the parcel at the front desk."


def make_address(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    navy = (0.075, 0.15, 0.27)
    slate = (0.29, 0.37, 0.49)
    blue = (0.12, 0.37, 0.78)
    with pdf.open() as doc:
        page = doc.new_page(width=612, height=792)
        page.draw_line((54, 41), (94, 41), color=blue, width=3)
        page.insert_text((54, 80), HEADING, fontname="helv", fontsize=25, color=navy)
        page.draw_line((54, 99), (558, 99), color=(0.8, 0.84, 0.9), width=0.75)
        for index, line in enumerate(ADDRESS):
            page.insert_text((54, 130 + index * 19), line,
                             fontname="helv", fontsize=13, color=navy)
        # Share a baseline with the address to catch row-only selection logic.
        page.insert_text((415, 168), REFERENCE, fontname="helv", fontsize=11, color=blue)
        page.insert_text((54, 271), NOTE, fontname="helv", fontsize=12, color=slate)
        doc.set_metadata({"title": "Delivery details - fictional test data"})
        doc.save(path, garbage=4, deflate=True)

    with pdf.open(path) as doc:
        page = doc[0]
        assert page.get_text().splitlines() == [HEADING, *ADDRESS, REFERENCE, NOTE]
        assert page.get_text(clip=pdf.Rect(50, 112, 330, 215)).splitlines() == list(ADDRESS)
        print(page.get_text(), end="")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    make_address(parser.parse_args().output)
