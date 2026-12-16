"""Single-request local PDF text editor. The wire format uses visible, top-left points."""
import json
import math
import os
import re
import sys
import tempfile
from collections import defaultdict
from dataclasses import dataclass
from functools import lru_cache
from itertools import groupby
from pathlib import Path

import pymupdf as pdf


class EditError(Exception):
    pass


def rgb(value):
    if not isinstance(value, str) or not re.fullmatch(r"#[0-9a-fA-F]{6}", value):
        raise EditError("颜色格式无效，请重新选择颜色。")
    return tuple(c / 255 for c in bytes.fromhex(value[1:]))


def rect_values(box):
    return dict(x=box.x0, y=box.y0, w=box.width, h=box.height)


def requested_rect(edit, bounds):
    x, y, w, h = (float(edit[k]) for k in ("x", "y", "w", "h"))
    if not all(map(math.isfinite, (x, y, w, h))) or w <= 0 or h <= 0:
        raise EditError("文字区域无效，请重新框选。")
    rect = pdf.Rect(x, y, x + w, y + h) & bounds
    if rect.is_empty:
        raise EditError("文字区域超出页面，请重新框选。")
    return rect


@dataclass
class Line:
    text: str
    spans: list
    box: pdf.Rect
    direction: tuple

    @property
    def main(self):
        return max(self.spans, key=lambda s: len(s["text"].strip()))

    def describe(self, page):
        s = self.main
        result = dict(text=self.text, size=s["size"], font=s["font"],
                      color=f'#{s["color"] & 0xFFFFFF:06X}',
                      **rect_values((self.box * page.rotation_matrix) & page.rect))
        if any(font_key(span["font"]) in INTER_FACES for span in self.spans):
            result["preserveByDefault"] = True
        dx, dy = self.direction
        angle = math.degrees(math.atan2(-dy, dx))
        if abs(angle - 90 * round(angle / 90)) < 0.01:
            result["directionAngle"] = (self.angle - page.rotation) % 360
        return result

    @property
    def angle(self):
        dx, dy = self.direction
        angle = math.degrees(math.atan2(-dy, dx))
        snapped = 90 * round(angle / 90)
        if abs(angle - snapped) > 1:
            raise EditError("倾斜文字暂不支持直接替换，请改用框选覆盖。")
        return snapped % 360


def compact_span(span, direction):
    # Font ascent plus descent may be much taller than the actual line.
    # Normalize in the text's local frame, including upside-down text.
    dx, dy = direction
    angle = math.degrees(math.atan2(-dy, dx))
    if abs(angle - 90 * round(angle / 90)) > 0.01:
        return
    matrix = pdf.Matrix(round(angle))
    box = pdf.Rect(span["bbox"]) * matrix
    size = span["size"]
    if not (size > 0 and box.height > size):
        return
    ascent, descent = span["ascender"], span["descender"]
    ratio = ascent / (ascent - descent) if ascent > 0 >= descent else 0.8
    box.y0 = (pdf.Point(span["origin"]) * matrix).y - size * ratio
    box.y1 = box.y0 + size
    span["bbox"] = tuple(box * ~matrix)


def visible_lines(page):
    # Do not decode large scanned page images while inspecting its text layer.
    flags = pdf.TEXTFLAGS_DICT & ~pdf.TEXT_PRESERVE_IMAGES
    blocks = page.get_text("dict", flags=flags)["blocks"]
    for block in blocks:
        for line in block.get("lines", []):
            spans = [s for s in line["spans"] if s.get("alpha", 255) and s["text"]]
            text = "".join(s["text"] for s in spans)
            if not text.strip():
                continue
            box = pdf.Rect()
            for span in spans:
                compact_span(span, line["dir"])
                box |= pdf.Rect(span["bbox"])
            if not box.is_empty and page.rect.intersects(box * page.rotation_matrix):
                yield Line(text, spans, box, line["dir"])


def matching_line(lines, rect, original):
    matches = [line for line in lines if line.text == original]
    def distance(line):
        return abs(line.box.tl - rect.tl) + abs(line.box.br - rect.br)
    if matches:
        line = min(matches, key=distance)
        if distance(line) < 3 or (line.box & rect).get_area() > 0.8 * line.box.get_area():
            return line
    raise EditError("找不到原来的文字，文件可能已变化。请重新打开文件并选择文字。")


@lru_cache(maxsize=16)
def builtin(name):
    return pdf.Font(name)


@lru_cache(maxsize=3)
def chinese_font(serif, bold):
    # Only select the known embeddable SC faces. The first face of Songti.ttc
    # is a different font. Some macOS installs omit supplemental fonts.
    if serif:
        filename = "/System/Library/Fonts/Supplemental/Songti.ttc"
        index = 1 if bold else 6
        expected = "Songti SC Bold" if bold else "Songti SC Regular"
    elif bold:
        filename = "/System/Library/Fonts/STHeiti Medium.ttc"
        index, expected = 1, "Heiti SC Medium"
    else:
        return builtin("china-s")
    if os.path.isfile(filename):
        try:
            face = pdf.Font()
            face.this = pdf.mupdf.fz_new_font_from_file(None, filename, index, 0)
            if face.name == expected and face.is_writable and face.flags["embed"]:
                return face
        except (RuntimeError, ValueError, AttributeError):
            pass
    return builtin("china-s")


def font_key(name):
    return re.sub(r"[^\w]", "", name.split("+")[-1].casefold())


# Use only files shipped with the engine. A PDF font name is never a path.
# Do not guess the weight or use regular for an unknown or variable instance.
INTER_DIR = Path(__file__).resolve().parent / "fonts" / "Inter"
INTER_FACES = {font_key(path.stem): path for path in INTER_DIR.glob("Inter*.ttf")}


@lru_cache(maxsize=36)
def bundled_face(key):
    path = INTER_FACES.get(key)
    if path is None:
        return None
    try:
        face = pdf.Font(fontfile=str(path))
        if font_key(face.name) == key and face.is_writable and face.flags["embed"]:
            return face
    except (RuntimeError, ValueError, OSError, pdf.mupdf.FzErrorBase):
        pass
    return None


def has_outline(face, ch, glyph=None):
    """A subset cmap can point to a glyph whose outlines were stripped."""
    try:
        gid = face.has_glyph(ord(ch)) if glyph is None else glyph
        if not gid or ch.isspace():
            return bool(gid)
        m = pdf.mupdf
        identity = m.FzMatrix(1, 0, 0, 1, 0, 0)
        path = m.fz_outline_glyph(face.this, gid, identity)
        if not path.m_internal:
            return False
        box = m.fz_bound_path(path, m.FzStrokeState(), identity)
        return box.x0 < box.x1 and box.y0 < box.y1
    except (AttributeError, TypeError, RuntimeError, ValueError):
        return False


def source_font(page, name, text, cache):
    for xref, ext, _, base, *_ in dict.fromkeys(page.get_fonts()):
        if xref <= 0 or ext not in ("ttf", "otf") or font_key(name) != font_key(base):
            continue
        if xref not in cache:
            try:
                data = page.parent.extract_font(xref)[3]
                face = pdf.Font(fontbuffer=data) if data else None
                cache[xref] = face if face and face.is_writable and face.flags["embed"] else None
            except (RuntimeError, ValueError):
                cache[xref] = None
        face = cache[xref]
        # A subset font often has no usable Unicode cmap for replacement characters.
        if face and all(has_outline(face, c) for c in set(text) if c != "\n"):
            return face
    return None


def choose_font(page, sample, family, text, cache):
    name = sample.get("font", "").lower()
    flags = sample.get("flags", 0)
    if name:
        embedded = source_font(page, name, text, cache)
        if embedded:
            return embedded
        inter = bundled_face(font_key(name))
        if inter and all(has_outline(inter, ch) for ch in set(text)):
            return inter
        # In some office PDFs SimSun has no Unicode cmap, while the same
        # document embeds a mapped NSimSun face with matching Latin metrics.
        if name == "simsun" and text.isascii():
            sister = source_font(page, "NSimSun", text, cache)
            if sister:
                return sister
    bold = bool(flags & 16) or "bold" in name
    italic = bool(flags & 2) or "italic" in name
    if family == "auto":
        if re.search("pingfang|heiti|yahei|sans|gothic|黑体|黑體|苹方", name):
            family = "sans"
        elif flags & 8 or "courier" in name:
            family = "mono"
        elif (flags & 4 and "heiti" not in name) or re.search("song|simsun|times|宋|明體", name):
            family = "serif"
        else:
            family = "sans"
    if (family == "serif" or bold) and re.search(r"[\u2e80-\u9fff\uf900-\ufaff]", text):
        return chinese_font(family == "serif", bold)
    names = {"sans": ("helv", "hebo", "heit", "hebi"),
             "serif": ("tiro", "tibo", "tiit", "tibi"),
             "mono": ("cour", "cobo", "coit", "cobi")}
    return builtin(names.get(family, names["sans"])[bold + 2 * italic])


def styled_rows(line, text, family):
    """Map unmodified prefix/suffix runs back to their source formatting."""
    if not line or family != "auto" or "\n" in text or len(line.spans) == 1:
        span = line.main if line and family == "auto" else {}
        return [[(s, span)] for s in text.split("\n")]
    before = len(os.path.commonprefix([line.text, text]))
    after = len(os.path.commonprefix([line.text[before:][::-1], text[before:][::-1]]))
    row = []
    old_end = new_start = 0
    for span in line.spans:
        old_end += len(span["text"])
        if old_end <= before and old_end < len(line.text):
            new_end = old_end
        elif old_end >= len(line.text) - after:
            new_end = old_end + len(text) - len(line.text)
        else:
            # When the entire label and value change together retain the
            # original character slots, then put any extra text in the last run.
            new_end = min(old_end, len(text) - after)
        if new_end > new_start:
            row.append((text[new_start:new_end], span))
        new_start = new_end
    return [row]


def draw_text(target, page, edit, rect, angle, line, cache):
    text = edit["text"].replace("\r\n", "\n").replace("\r", "\n").expandtabs(4)
    if not text.strip():
        return
    # Work in the baseline's local coordinate frame. Convert back only once,
    # so cropped pages and pages with /Rotate use the same placement math.
    local = pdf.Matrix(angle)
    box = rect * local
    family = edit.get("font", "auto")
    requested = float(edit["size"])
    if not math.isfinite(requested) or requested <= 0:
        raise EditError("请设置大于零的字号。")
    rows = styled_rows(line, text, family)
    retain_colors = line and int(edit["color"][1:], 16) == line.main["color"]
    leading = 1.2
    width = 0
    runs = []
    for i, row in enumerate(rows):
        x = 0
        for value, span in row:
            if not value:
                continue
            face = choose_font(page, span, family, value, cache)
            for ch in set(value):
                if ord(ch) > 0xFFFF or not face.has_glyph(ord(ch), fallback=True):
                    raise EditError(f"当前字体不支持字符「{ch}」，请换用其他文字。")
            ratio = span["size"] / line.main["size"] if span else 1
            color = rgb(f'#{span["color"]:06X}' if span and retain_colors else edit["color"])
            runs.append((i, x, value, span, face, ratio, color))
            x += ratio * face.text_length(value, 1, language="zh-Hans")
        width = max(width, x)
    em_height = 1 + (len(rows) - 1) * leading
    size = min(requested, box.width / max(width, 0.01), box.height / em_height)
    if size < 1:
        raise EditError("文字过多，缩小后将无法阅读。请减少文字或扩大框选区域。")
    top = box.y0 + (box.height - size * em_height) / 2 + 0.83 * size
    for i, x, value, span, face, ratio, color in runs:
        baseline = top + i * leading * size
        if line and len(rows) == 1:
            baseline = (pdf.Point((span or line.main)["origin"]) * local).y
        start = pdf.Point(box.x0 + size * x, baseline) * ~local
        writer = pdf.TextWriter(target.rect)
        writer.append(start, value, font=face, fontsize=size * ratio, language="zh-Hans")
        writer.write_text(target, color=color, opacity=span.get("alpha", 255) / 255,
                          morph=(start, pdf.Matrix(angle)) if angle else None)


# Preserve styles using original PDF resources. In particular, TextWriter would
# silently remap the standard Helvetica, Courier and Times faces to Nimbus.
STANDARD = {name for name in pdf.Base14_fontdict.values()
            if name.startswith(("Helvetica", "Times-", "Courier"))}
EAST_ASIAN = {"Heiti": "china-s", "Song": "china-ss", "Fangti": "china-t",
              "Ming": "china-ts", "Gothic": "japan", "Mincho": "japan-s",
              "Dotum": "korea", "Batang": "korea-s"}


def row_label(edit):
    n = edit.get("batchRow")
    return f"第 {n} 行：" if n else ""


@lru_cache(maxsize=16)
def installed_face(name):
    # Use only an exact PostScript face, never a family-level match.
    key = font_key(name)
    if key in INTER_FACES:
        return bundled_face(key)
    if name == "Droid Sans Fallback Regular":
        return builtin("china-s")
    for family, names, variants in (
            ("NimbusSans", ("helv", "hebo", "heit", "hebi"), ("Regular", "Bold", "Italic", "BoldItalic")),
            ("NimbusRoman", ("tiro", "tibo", "tiit", "tibi"), ("Regular", "Bold", "Italic", "BoldItalic")),
            ("NimbusMonoPS", ("cour", "cobo", "coit", "cobi"), ("Regular", "Bold", "Italic", "BoldItalic"))):
        for alias, variant in zip(names, variants):
            if name == family + "-" + variant:
                return builtin(alias)
    for prefix, family in (("Arial", "Arial"), ("TimesNewRomanPS", "Times New Roman"),
                           ("CourierNewPS", "Courier New"), ("Verdana", "Verdana"),
                           ("Georgia", "Georgia")):
        for style in ("", "Bold", "Italic", "Bold Italic"):
            ps = prefix + ("-" + style.replace(" ", "") if style else "")
            if family not in ("Georgia", "Verdana"):
                ps += "MT"
            if ps == name:
                path = Path("/System/Library/Fonts/Supplemental") / ((family + " " + style).strip() + ".ttf")
                if path.is_file():
                    face = pdf.Font(fontfile=str(path))
                    if face.is_writable and face.flags["embed"]:
                        return face
    if name in ("STSongti-SC-Regular", "STSongti-SC-Bold", "STHeitiSC-Medium"):
        face = chinese_font("Songti" in name, "Regular" not in name)
        if face.name != "Droid Sans Fallback Regular":
            return face
    collection = {
        "STHeitiSC-Light": ("STHeiti Light.ttc", 1, "Heiti SC Light"),
        "STSongti-SC-Light": ("Supplemental/Songti.ttc", 3, "Songti SC Light"),
        "STSong": ("Supplemental/Songti.ttc", 4, "STSong Regular"),
    }.get(name)
    if collection:
        relative, index, expected = collection
        path = Path("/System/Library/Fonts") / relative
        if path.is_file():
            try:
                face = pdf.Font()
                face.this = pdf.mupdf.fz_new_font_from_file(None, str(path), index, 0)
                if face.name == expected and face.is_writable and face.flags["embed"]:
                    return face
            except (RuntimeError, ValueError, AttributeError, pdf.mupdf.FzErrorBase):
                pass
    return None


def cid_table(doc, xref, desc):
    """Reverse the PDF's ToUnicode map even when a subset lost its TTF cmap."""
    cmap_key = doc.xref_get_key(xref, "ToUnicode")
    if cmap_key[0] != "xref":
        return None
    face = pdf.Font(fontbuffer=doc.extract_font(xref)[3])
    m = pdf.mupdf
    d = m.pdf_document_from_fz_document(doc)
    ref = m.pdf_new_indirect(d, int(cmap_key[1].split()[0]), 0)
    cmap = m.pdf_load_embedded_cmap(d, ref)
    glyph_map = doc.xref_get_key(desc, "CIDToGIDMap")
    lookup = doc.xref_stream(int(glyph_map[1].split()[0])) if glyph_map[0] == "xref" else None
    mapping = {}
    for cid in range(1, 65536):
        unicode = m.pdf_lookup_cmap(cmap, cid)
        if 0 < unicode <= 0xffff:
            gid = int.from_bytes(lookup[2*cid:2*cid+2], "big") if lookup else cid
            if gid:
                mapping[chr(unicode)] = (cid, gid)
    if " " not in mapping and "\xa0" in mapping:
        mapping[" "] = mapping["\xa0"]
    return face, mapping


def copy_resource(target, doc, xref, cache):
    # Graft the original font dictionary, widths and ToUnicode into the
    # overlay. This keeps native and newly embedded runs in reading order.
    key = ("copied", xref)
    if key not in cache:
        m = pdf.mupdf
        src = m.pdf_document_from_fz_document(doc)
        dst = m.pdf_document_from_fz_document(target.parent)
        ref = m.pdf_graft_object(dst, m.pdf_new_indirect(src, xref, 0))
        cache[key] = m.pdf_to_num(ref)
    alias = f"Original{xref}"
    resource = target.parent.xref_get_key(target.xref, "Resources")
    target.parent.xref_set_key(int(resource[1].split()[0]), "Font/" + alias, f"{cache[key]} 0 R")
    return "/" + alias


def exact_resource(target, page, name, text, cache):
    """Return (font resource, encoded run, missing chars) for an exact subset."""
    best = (None, None, set(text))
    for xref, ext, _, base, _, enc in dict.fromkeys(page.get_fonts()):
        if enc != "Identity-H" or ext not in ("ttf", "otf", "cid", "cff"):
            continue
        doc = page.parent
        child = re.search(r"(\d+)\s+\d+\s+R", doc.xref_get_key(xref, "DescendantFonts")[1])
        if not child:
            continue
        desc = int(child[1])
        child_name = doc.xref_get_key(desc, "BaseFont")[1].lstrip("/")
        if font_key(name) not in (font_key(base), font_key(child_name)):
            continue
        key = ("cid", xref)
        if key not in cache:
            try:
                cache[key] = cid_table(doc, xref, desc)
            except (RuntimeError, ValueError, AttributeError, TypeError, pdf.mupdf.FzErrorBase):
                cache[key] = None
        if not cache[key]:
            continue
        face, cmap = cache[key]
        missing = {c for c in set(text) if c not in cmap or not has_outline(face, c, cmap[c][1])}
        if not missing:
            code = "".join(f"{cmap[c][0]:04x}" for c in text)
            return copy_resource(target, doc, xref, cache), "[<" + code + ">]", set()
        if len(missing) < len(best[2]):
            best = (None, None, missing)
    return best


def preserved_run(target, page, value, span, start, angle, allow, cache):
    """Write at the source em size and baseline. Return advance in PDF points."""
    name = span.get("font", "")
    size = span["size"]
    color = rgb(f'#{span["color"]:06X}')
    alpha = span.get("alpha", 255) / 255
    face = code = resource = None
    missing = set(value)
    if name in STANDARD:
        try:
            encoded = value.encode("cp1252")
            missing = {c for c in value if not has_outline(builtin(name), c)}
            if not missing:
                code = "[<" + encoded.hex() + ">]"
                resource = name
        except UnicodeEncodeError:
            missing = {c for c in value if not c.encode("cp1252", "ignore")}
    elif name in EAST_ASIAN:
        missing = {c for c in value if not has_outline(builtin("china-s"), c)}
        if not missing:
            resource = EAST_ASIAN[name]
            code = "[<" + value.encode("utf-16-be").hex() + ">]"
    elif name:
        key = font_key(name)
        resource, code, missing = exact_resource(target, page, name, value, cache)
        if not resource:
            face = source_font(page, name, value, cache) or installed_face(name)
            if face:
                missing = {c for c in set(value) if not has_outline(face, c)}
                if missing:
                    face = None
                elif key in INTER_FACES and face is bundled_face(key):
                    # The bundled TrueType faces use Identity-H with CID = GID.
                    # Write Tf directly: TextWriter may also scale the text matrix
                    # slightly for fractional point sizes, or pick a fallback.
                    alias = "ZJ" + key
                    target.insert_font(fontname=alias, fontfile=str(INTER_FACES[key]))
                    resource = "/" + alias
                    code = "[<" + "".join(f"{face.has_glyph(ord(c)):04x}" for c in value) + ">]"
    if not resource and not face:
        if not allow:
            chars = "".join(dict.fromkeys(c for c in value if c in missing))[:12]
            raise EditError(f"原字体 {name} 无法准确写入「{chars}」。请更换文字，或开启「允许替代字体」。")
        if missing and set(value) - missing:
            # Even with explicit fallback consent, keep every supported run
            # in the original font. Only use substitution for missing glyphs.
            delta = 0
            for _, run in groupby(value, key=missing.__contains__):
                pos = start + pdf.Point(delta, 0) * pdf.Matrix(-angle)
                delta += preserved_run(target, page, "".join(run), span, pos, angle, True, cache)
            return delta
        face = choose_font(page, span, "auto", value, cache)
        for ch in value:
            if ord(ch) > 0xffff or not face.has_glyph(ord(ch), fallback=True):
                raise EditError(f"替代字体也无法写入「{ch}」，请更换文字。")
    if resource:
        target.insert_text(start, code, fontname=resource, fontsize=size, color=color,
                           rotate=angle, fill_opacity=alpha)
        if name in STANDARD:
            return builtin(name).text_length(value, size)
        # Text trace is not clipped at the page edge, unlike get_text("dict").
        trace = target.get_texttrace()[-1]
        actual = "".join(chr(c[0]) for c in trace["chars"])
        if (font_key(trace["font"]) != font_key(name)
                or not math.isclose(trace["size"], size, abs_tol=0.001)
                or actual.replace("\xa0", " ") != value.replace("\xa0", " ")
                or any(c[1] == 0 for c in trace["chars"])):
            raise EditError(f"无法验证原字体 {name}，请换用其他文字。")
        if name in EAST_ASIAN:
            return size * len(value)
        return (pdf.Rect(trace["bbox"]) * pdf.Matrix(angle)).width
    writer = pdf.TextWriter(target.rect)
    writer.append(start, value, font=face, fontsize=size, language="zh-Hans")
    writer.write_text(target, color=color, opacity=alpha,
                      morph=(start, pdf.Matrix(angle)) if angle else None)
    if not allow:
        trace = target.get_texttrace()[-1]
        if font_key(trace["font"]) != font_key(name):
            raise EditError(f"未能匹配原字体 {name}，请开启「允许替代字体」。")
        if not math.isclose(trace["size"], size, abs_tol=0.001):
            raise EditError("无法保留原字号，请检查文字区域。")
        if font_key(name) in INTER_FACES:
            actual = "".join(chr(c[0]) for c in trace["chars"])
            if (actual.replace("\xa0", " ") != value.replace("\xa0", " ")
                    or any(c[1] == 0 for c in trace["chars"])):
                raise EditError(f"无法验证原字体 {name}，请换用其他文字。")
    return face.text_length(value, size, language="zh-Hans")


def draw_preserved(target, page, edit, rect, line, rotation, lines, prepared, cache):
    text = edit["text"].expandtabs(4)
    if "\n" in text or "\r" in text:
        raise EditError("原文行数不足。请将每行文字分别对应到一个原文行。")
    if not text.strip():
        return 0
    allow = edit.get("allowFallback", False)
    angle = line.angle if line else rotation
    local = pdf.Matrix(angle)
    box = rect * local
    end = box.x0
    if line:
        dx, dy = line.direction
        degrees = math.degrees(math.atan2(-dy, dx))
        if abs(degrees - 90 * round(degrees / 90)) > .01:
            raise EditError("无法准确保留倾斜文字方向，请改为单独编辑。")
        ends = edit.get("_bulkEnds")
        if ends:
            rows = [[(text[a:b], span) for a, b, span in zip([0] + ends, ends, line.spans) if b > a]]
        else:
            rows = styled_rows(line, text, "auto")
        startx = (pdf.Point(line.spans[0]["origin"]) * local).x
        maximum = (page.rect * local).x1
        obstacles = [l.box for l in lines if l is not line]
        obstacles.extend(r for e, r, item in prepared if item is None and e is not edit)
        for obstacle in obstacles:
            other = obstacle * local
            overlap = min(box.y1, other.y1) - max(box.y0, other.y0)
            if overlap > min(box.height, other.height) * .25 and other.x0 > startx:
                maximum = min(maximum, other.x0)
    else:
        if not allow:
            raise EditError("扫描页无法确定原字体，请开启「允许替代字体」。")
        size = edit["size"]
        if not 0 < size <= box.height + 0.01:
            raise EditError("原字号超出选框高度，请调整选框。")
        startx, maximum = box.x0, box.x1
        origin = pdf.Point(startx, (box.y0 + box.y1) / 2 + size * .33) * ~local
        rows = [[(text, dict(size=size, color=int(edit["color"][1:], 16), origin=origin))]]
    for value, span in rows[0]:
        origin = pdf.Point(span["origin"]) * local
        x = max(origin.x, end) if end > box.x0 else origin.x
        start = pdf.Point(x, origin.y) * ~local
        end = x + preserved_run(target, page, value, span, start, angle, allow, cache)
        if end > maximum + .05:
            raise EditError("保持原字号时宽度不足，会超出选框、页面或碰到右侧文字。请缩短文字。")
    return end - startx


def clear_text(page, lines):
    # Full font bounding boxes often intersect the rows above and below.
    # A narrow strip through each span removes just the intended glyphs.
    for line in lines:
        for span in line.spans:
            box = pdf.Rect(span["bbox"])
            if line.angle in (0, 180):
                box.y0 += box.height * 0.45
                box.y1 = box.y0 + box.height * 0.18
            else:
                box.x0 += box.width * 0.45
                box.x1 = box.x0 + box.width * 0.18
            if not box.is_empty:
                page.add_redact_annot(box, fill=False, cross_out=False)
    if lines:
        page.apply_redactions(images=0, graphics=0, text=0)


def compose_page(page, edits, overlays, cache, widths):
    rotation = page.rotation
    screen = page.rect
    transform = page.derotation_matrix
    lines = list(visible_lines(page)) if any(e["mode"] == "replace" for e in edits) else []
    prepared = []
    for edit in edits:
        mode = edit["mode"]
        if mode not in ("add", "replace", "cover"):
            raise EditError("不支持此编辑方式。")
        rect = requested_rect(edit, screen) * transform
        line = None
        if mode == "replace":
            try:
                line = matching_line(lines, rect, edit["original"])
            except EditError as exc:
                raise EditError(row_label(edit) + str(exc)) from exc
            if edit.get("preserveStyle") and edit["text"] == line.text:
                if edit.get("id"):
                    widths[edit["id"]] = (line.box * pdf.Matrix(line.angle)).width
                continue
            rect = line.box
        prepared.append((edit, rect, line))
    replace = [line for _, _, line in prepared if line]
    covers = [(e, r) for e, r, _ in prepared if e["mode"] == "cover"]
    if (replace or covers) and any(page.annots(types=[pdf.PDF_ANNOT_REDACT])):
        raise EditError("此页包含尚未应用的 PDF 涂黑标记。请先处理这些标记，再编辑本页。")
    if rotation:
        page.set_rotation(0)
    clear_text(page, replace)
    if covers:
        for _, rect in covers:
            page.add_redact_annot(rect, fill=False, cross_out=False)
        page.apply_redactions(images=2, graphics=0, text=0)
    overlay = overlays.new_page(width=page.rect.width, height=page.rect.height)
    for edit, rect in covers:
        # Bleed over the pixel boundary to avoid a thin white seam from the
        # image redaction when antialiased by PDFKit or Poppler.
        fill = rgb(edit.get("fill", "#FFFFFF"))
        overlay.draw_rect(rect, color=fill, fill=fill, width=1.25)
    for edit, rect, line in prepared:
        if edit.get("preserveStyle"):
            try:
                width = draw_preserved(overlay, page, edit, rect, line, rotation, lines, prepared, cache)
            except EditError as exc:
                raise EditError(row_label(edit) + str(exc)) from exc
            if edit.get("id"):
                widths[edit["id"]] = width
        else:
            draw_text(overlay, page, edit, rect, line.angle if line else rotation, line, cache)
    if rotation:
        page.set_rotation(rotation)
    return overlay.number


def render(doc, request):
    src, dst = Path(request["src"]), Path(request["dst"])
    if src.resolve() == dst.resolve() or (dst.exists() and src.samefile(dst)):
        raise EditError("请另存为新的 PDF，避免覆盖原文件。")
    grouped = defaultdict(list)
    for edit in request["edits"]:
        grouped[page_number(doc, edit)].append(edit)
    # Only subset replacement fonts. Re-subsetting the user's document can
    # damage text or forms on unrelated pages.
    with pdf.open() as overlays:
        cache = {}
        widths = {}
        pages = {}
        for i, edits in grouped.items():
            try:
                pages[i] = compose_page(doc[i], edits, overlays, cache, widths)
            except Exception as exc:
                if request.get("cmd") != "bulk":
                    raise
                detail = str(exc) if isinstance(exc, EditError) else "无法保留原文字样式，请检查该页。"
                raise EditError(f"第 {i + 1} 页，{detail}") from exc
        if pages:
            overlays.subset_fonts()
        for i, overlay_id in pages.items():
            if not overlays[overlay_id].get_contents():
                continue
            page = doc[i]
            rotation = page.rotation
            if rotation:
                page.set_rotation(0)
            page.show_pdf_page(page.rect, overlays, pno=overlay_id)
            if rotation:
                page.set_rotation(rotation)
    # Atomic replacement also protects an earlier preview on save failure.
    with tempfile.TemporaryDirectory(dir=dst.parent, prefix=".pdfedit-") as folder:
        temporary = os.path.join(folder, "result.pdf")
        doc.save(temporary, garbage=3, deflate=True, encryption=pdf.PDF_ENCRYPT_KEEP)
        os.replace(temporary, dst)
    return {"ok": True, "widths": widths} if widths else {"ok": True}


def page_number(doc, obj):
    n = obj["page"]
    if not isinstance(n, int) or not 0 <= n < doc.page_count:
        raise EditError("找不到指定页，请重新选择页码。")
    return n


def split_query(request):
    def lines(value):
        if not isinstance(value, str):
            raise EditError("请输入查找和替换文字。")
        return re.sub(r"\r\n?|[\u2028\u2029]", "\n", value).split("\n")
    query = lines(request["find"])
    if len(query) > 1 and not query[-1]:
        query.pop()
    if len(query) > 1:
        query = [s.strip() for s in query]
    if not all(query):
        raise EditError("查找文字不能为空，多行查找时请去掉空白行。")
    values = lines(request["replacement"])
    if len(values) == len(query) + 1 and not values[-1]:
        values.pop()
    if not any(values):
        values = [""] * len(query)
    if len(query) != len(values):
        raise EditError("查找和替换的行数必须一致，清空替换文字可删除整段。")
    flags = 0 if request.get("caseSensitive", True) else re.IGNORECASE
    return [re.compile(re.escape(q), flags) for q in query], values


def consecutive_matches(lines, patterns):
    """Find non-overlapping groups in reading order, never across columns or pages."""
    directions = defaultdict(list)
    for i, line in enumerate(lines):
        dx, dy = line.direction
        angle = round(math.degrees(math.atan2(-dy, dx))) % 360
        box = line.box * pdf.Matrix(angle)
        directions[angle].append((box, i))
    for entries in directions.values():
        entries.sort(key=lambda item: (item[0].y0, item[0].x0))
        consumed = set()
        for pos, (first, i) in enumerate(entries):
            if i in consumed or not patterns[0].fullmatch(lines[i].text.strip()):
                continue
            matched = [i]
            previous = first
            for box, j in entries[pos + 1:]:
                em = max(first.height, box.height)
                if box.y0 - previous.y1 > max(48, 4 * em):
                    break
                if box.y0 < previous.y0 + min(box.height, previous.height) * .5:
                    continue
                overlap = min(first.x1, box.x1) - max(first.x0, box.x0)
                if overlap <= 0:
                    continue
                aligned = min(abs(first.x0 - box.x0), abs(first.x1 - box.x1),
                              abs((first.x0 + first.x1 - box.x0 - box.x1) / 2))
                if aligned > em * 2 and overlap < .6 * min(first.width, box.width):
                    continue
                # An intervening line in this column breaks the paragraph.
                if j in consumed or not patterns[len(matched)].fullmatch(lines[j].text.strip()):
                    break
                matched.append(j)
                previous = box
                if len(matched) == len(patterns):
                    consumed.update(matched)
                    yield matched
                    break


def replaced_run_ends(line, matches, length):
    """Map each old font boundary through every non-overlapping substitution."""
    current = next(matches, None)
    boundary = shift = 0
    ends = []
    for span in line.spans:
        boundary += len(span["text"])
        while current and current.end() <= boundary:
            shift += length - (current.end() - current.start())
            current = next(matches, None)
        end = boundary + shift
        if current and current.start() < boundary:
            end = min(end, current.start() + shift + length)
        ends.append(end)
    return ends


def scan_matches(page, lines, patterns, values, allow_fallback):
    edits = []

    def replace(i, text):
        line = lines[i]
        if line.text == text:
            return
        edit = line.describe(page)
        edit.update(mode="replace", original=line.text, text=text, page=page.number,
                    font="auto", preserveStyle=True, allowFallback=allow_fallback, batchRow=i + 1)
        if len(patterns) == 1 and len(line.spans) > 1:
            edit["_bulkEnds"] = replaced_run_ends(line, patterns[0].finditer(line.text), len(values[0]))
        edits.append(edit)

    count = 0
    if len(patterns) == 1:
        for i, line in enumerate(lines):
            # A callable avoids interpreting backslashes in the replacement.
            text, hits = patterns[0].subn(lambda _: values[0], line.text)
            if hits:
                replace(i, text)
                count += hits
    else:
        for group in consecutive_matches(lines, patterns):
            for i, value in zip(group, values):
                replace(i, value)
            count += 1
    return count, edits


def validate_document(doc):
    if not doc.is_pdf:
        raise EditError("请打开 PDF 格式的文件。")
    if doc.needs_pass:
        raise EditError("此 PDF 需要密码，请先解锁，再打开可编辑的副本。")


def bulk(request):
    """Scan all pages before rendering. A failed row never creates a partial output."""
    status = dict(ok=False, count=0, pages=[], pageCount=0, skippedPages=[])
    try:
        with pdf.open(request["src"]) as doc:
            status["pageCount"] = doc.page_count
            validate_document(doc)
            patterns, values = split_query(request)
            edits = []
            for page in doc:
                number = page.number + 1
                try:
                    lines = list(visible_lines(page))
                    if not lines:
                        status["skippedPages"].append(number)
                        continue
                    hits, changes = scan_matches(page, lines, patterns, values,
                                                 request.get("allowFallback", False))
                except Exception as exc:
                    raise EditError(f"第 {number} 页文字读取失败，请检查该页。") from exc
                if hits:
                    status["count"] += hits
                    status["pages"].append(number)
                    edits.extend(changes)
            if status["count"]:
                if not doc.permissions & pdf.PDF_PERM_MODIFY:
                    raise EditError("此 PDF 已限制内容修改，请使用允许编辑的副本。")
                render(doc, dict(request, edits=edits))
            status["ok"] = True
    except EditError as exc:
        status["error"] = str(exc)
    except (pdf.FileDataError, pdf.EmptyFileError):
        status["error"] = "无法读取 PDF，文件可能为空或已损坏。"
    except (FileNotFoundError, pdf.FileNotFoundError):
        status["error"] = "找不到文件或保存目录，请检查文件位置。"
    except PermissionError:
        status["error"] = "没有权限读取或写入文件，请检查文件权限或另选目录。"
    except Exception as exc:
        print(repr(exc), file=sys.stderr)
        status["error"] = "无法生成 PDF 预览，请检查文件和保存位置。"
    return status


def run(request):
    if request["cmd"] == "bulk":
        return bulk(request)
    with pdf.open(request["src"]) as doc:
        validate_document(doc)
        if request["cmd"] == "inspect":
            page = doc[page_number(doc, request)]
            return dict(width=page.rect.width, height=page.rect.height,
                        lines=[line.describe(page) for line in visible_lines(page)])
        if request["cmd"] == "render":
            if not doc.permissions & pdf.PDF_PERM_MODIFY:
                raise EditError("此 PDF 已限制内容修改，请使用允许编辑的副本。")
            return render(doc, request)
        raise EditError("无法识别编辑请求。")


def main():
    # stdout is reserved exclusively for the UTF-8 JSON reply.
    pdf.set_messages(stream=sys.stderr)
    try:
        result = run(json.load(sys.stdin.buffer))
    except EditError as exc:
        result = {"error": str(exc)}
    except (pdf.FileDataError, pdf.EmptyFileError):
        result = {"error": "无法读取 PDF，文件可能为空或已损坏。"}
    except (FileNotFoundError, pdf.FileNotFoundError):
        result = {"error": "找不到文件或保存目录，请检查文件位置。"}
    except PermissionError:
        result = {"error": "没有权限读取或写入文件，请检查文件权限或另选目录。"}
    except Exception as exc:
        print(repr(exc), file=sys.stderr)
        result = {"error": "无法处理此 PDF，请检查文件、文字区域和保存位置。"}
    sys.stdout.buffer.write(json.dumps(result, ensure_ascii=False).encode("utf-8"))


if __name__ == "__main__":
    main()
