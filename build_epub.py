import argparse
import hashlib
import html
import json
import statistics
import uuid
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from xml.etree import ElementTree as ET


def load_pages(root):
    pages = []
    for path in sorted(root.glob("page-*.json")):
        page = json.loads(path.read_text(encoding="utf-8"))
        image = root / page["file"]
        page["sha256_actual"] = hashlib.sha256(image.read_bytes()).hexdigest()
        if page["sha256_actual"] != page["sha256"]:
            raise ValueError(f"Image hash mismatch: {image}")
        page["image_path"] = image
        pages.append(page)
    if not pages:
        raise ValueError(f"No pages found in {root}")
    return pages


def paragraphs(lines):
    if not lines:
        return []
    median_height = statistics.median(line["height"] for line in lines)
    groups = []
    current = []
    previous = None
    for line in lines:
        if previous is not None:
            gap = line["y"] - (previous["y"] + previous["height"])
            if gap > median_height * 1.1:
                groups.append(current)
                current = []
        current.append(line["text"])
        previous = line
    if current:
        groups.append(current)
    result = []
    for group in groups:
        text = ""
        for line in group:
            if not text:
                text = line
            elif text.endswith("-"):
                text += line
            else:
                text += " " + line
        result.append(text)
    return result


def xhtml_page(page, fixed, language):
    title = f"Page {page['index']}"
    if fixed:
        body = (
            f'<div class="page"><img src="../images/{page["file"]}" '
            f'alt="{title}" width="{page["width"]}" height="{page["height"]}"/></div>'
        )
        style = "html,body{margin:0;padding:0;width:100%;height:100%;background:#fff}.page{width:100%;height:100%;text-align:center}img{max-width:100%;max-height:100%;object-fit:contain}"
    else:
        body = "".join(f"<p>{html.escape(text)}</p>" for text in paragraphs(page["lines"]))
        style = "body{font-family:serif;line-height:1.65;margin:5%}p{margin:0 0 1em}"
    return (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<!DOCTYPE html>'
        f'<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="{language}" lang="{language}">'
        f"<head><title>{title}</title><meta charset=\"utf-8\"/><style>{style}</style></head>"
        f"<body>{body}</body></html>"
    )


def build(root, destination, fixed, title, language):
    pages = load_pages(root)
    identifier = f"urn:uuid:{uuid.uuid4()}"
    modified = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    title = f"{title} Fixed-Layout" if fixed else f"{title} Reflowable"
    page_xhtml = {page["index"]: xhtml_page(page, fixed, language) for page in pages}
    nav_items = "".join(
        f'<li><a href="{"fixed" if fixed else "text"}/page-{page["index"]:04d}.xhtml">Page {page["index"]}</a></li>'
        for page in pages
    )
    nav = (
        '<?xml version="1.0" encoding="utf-8"?>'
        f'<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="{language}" lang="{language}">'
        '<head><title>Contents</title><meta charset="utf-8"/></head><body>'
        f'<nav epub:type="toc" id="toc"><h1>Contents</h1><ol>{nav_items}</ol></nav>'
        "</body></html>"
    )
    nav_points = "".join(
        f'<navPoint id="navPoint-{page["index"]}" playOrder="{page["index"]}">'
        f'<navLabel><text>Page {page["index"]}</text></navLabel>'
        f'<content src="{"fixed" if fixed else "text"}/page-{page["index"]:04d}.xhtml"/></navPoint>'
        for page in pages
    )
    ncx = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
        f'<head><meta name="dtb:uid" content="{identifier}"/></head>'
        f"<docTitle><text>{title}</text></docTitle><navMap>{nav_points}</navMap></ncx>"
    )
    manifest = [
        '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
        '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
    ]
    spine = []
    for page in pages:
        folder = "fixed" if fixed else "text"
        manifest.append(
            f'<item id="page-{page["index"]}" href="{folder}/page-{page["index"]:04d}.xhtml" media-type="application/xhtml+xml"/>'
        )
        spine.append(f'<itemref idref="page-{page["index"]}"/>')
        if fixed:
            manifest.append(
                f'<item id="image-{page["index"]}" href="images/{page["file"]}" media-type="image/png"/>'
            )
    layout = '<meta property="rendition:layout">pre-paginated</meta>' if fixed else '<meta property="rendition:layout">reflowable</meta>'
    opf = (
        '<?xml version="1.0" encoding="utf-8"?>'
        f'<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="{language}">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        f'<dc:identifier id="bookid">{identifier}</dc:identifier>'
        f"<dc:title>{title}</dc:title><dc:language>{language}</dc:language>"
        f'<meta property="dcterms:modified">{modified}</meta>{layout}'
        "</metadata>"
        f'<manifest>{"".join(manifest)}</manifest><spine toc="ncx">{"".join(spine)}</spine></package>'
    )
    container = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
        "</rootfiles></container>"
    )

    destination.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(destination, "w") as book:
        book.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        book.writestr("META-INF/container.xml", container, compress_type=zipfile.ZIP_DEFLATED)
        book.writestr("OEBPS/content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)
        book.writestr("OEBPS/nav.xhtml", nav, compress_type=zipfile.ZIP_DEFLATED)
        book.writestr("OEBPS/toc.ncx", ncx, compress_type=zipfile.ZIP_DEFLATED)
        for page in pages:
            folder = "fixed" if fixed else "text"
            book.writestr(
                f"OEBPS/{folder}/page-{page['index']:04d}.xhtml",
                page_xhtml[page["index"]],
                compress_type=zipfile.ZIP_DEFLATED,
            )
            if fixed:
                book.write(page["image_path"], f"OEBPS/images/{page['file']}", compress_type=zipfile.ZIP_DEFLATED)

    with zipfile.ZipFile(destination) as book:
        first = book.infolist()[0]
        assert first.filename == "mimetype" and first.compress_type == zipfile.ZIP_STORED
        for name in book.namelist():
            if name.endswith((".xhtml", ".opf", ".ncx", ".xml")):
                ET.fromstring(book.read(name))
    return pages


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("pages", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--title", default="OCR Export")
    parser.add_argument("--language", default="en")
    args = parser.parse_args()
    reflowable = args.output.parent / f"{args.output.stem}-reflowable.epub"
    fixed = args.output.parent / f"{args.output.stem}-fixed.epub"
    pages = build(args.pages, reflowable, False, args.title, args.language)
    build(args.pages, fixed, True, args.title, args.language)
    mean = statistics.mean(page["meanConfidence"] for page in pages)
    low = [page["index"] for page in pages if page["meanConfidence"] < 0.8]
    print(f"REFLOWABLE={reflowable}")
    print(f"FIXED={fixed}")
    print(f"PAGES={len(pages)} MEAN_CONFIDENCE={mean:.3f} LOW_CONFIDENCE={low}")


if __name__ == "__main__":
    main()
