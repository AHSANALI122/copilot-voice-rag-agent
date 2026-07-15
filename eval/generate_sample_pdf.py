#!/usr/bin/env python3
"""F11: generates eval/sample_docs/ma_enterprises_handbook.pdf from HANDBOOK_TEXT below.

No PDF library is available in this environment (reportlab/fpdf/pypdf all absent) and adding
one just to produce a one-page test fixture isn't worth the new dependency, so this writes a
minimal valid PDF (Type1/Helvetica, plain text objects) by hand -- object offsets and the xref
table are computed as the file is assembled. Re-run this after editing HANDBOOK_TEXT to
regenerate the PDF (and keep eval/golden_dataset.json's expected facts in sync).
"""
import os

HANDBOOK_TEXT = """MA Enterprises Employee & Client Handbook

1. About MA Enterprises
MA Enterprises was founded in 2019 and is headquartered in Lahore, Pakistan. The company
provides AI-powered automation consulting to small and medium businesses across South Asia.
As of this year, MA Enterprises employs 42 people across three departments: Engineering,
Client Success, and Operations.

2. Paid Time Off (PTO) Policy
Full-time employees accrue 18 days of paid time off per calendar year, plus 10 public
holidays. PTO requests must be submitted at least 5 business days in advance through the
internal HR portal. Unused PTO of up to 5 days may be carried over into the next calendar
year; any remaining balance beyond that is forfeited on December 31st.

3. Remote Work Policy
MA Enterprises operates a hybrid work model. Employees are expected to work from the Lahore
office at least 2 days per week, and Tuesday and Thursday are mandatory in-office days. Fully
remote work requires written approval from a department lead and is reviewed every 6 months.

4. IT Support
The IT Support desk is available Monday through Friday, 9 AM to 6 PM Pakistan Standard Time.
Support tickets can be filed at support@maenterprises.example or by calling extension 4100.
The average first-response time for IT tickets is 2 business hours.

5. Client Refund Policy
Clients on a monthly subscription plan may request a full refund within 14 days of their
initial payment. After the 14-day window, subscriptions are non-refundable but can be
cancelled at any time, effective at the end of the current billing cycle. Annual plans carry
a 30-day refund window.

6. Flagship Product: VoiceRAG Copilot
MA Enterprises' flagship product, VoiceRAG Copilot, comes with a standard 12-month warranty
covering software defects and includes free onboarding support for the first 90 days.
Enterprise-tier customers receive a dedicated account manager and a guaranteed 4-hour
incident response SLA.

7. Data Privacy
Client documents uploaded to MA Enterprises' systems are retained for the duration of the
active contract and deleted within 30 days of contract termination, unless a longer
retention period is required by law.
"""

HERE = os.path.dirname(os.path.abspath(__file__))
OUT_PATH = os.path.join(HERE, "sample_docs", "ma_enterprises_handbook.pdf")

PAGE_WIDTH, PAGE_HEIGHT = 612, 792
MARGIN_LEFT, MARGIN_TOP = 50, 750
LINE_HEIGHT = 14
MAX_CHARS = 92
LINES_PER_PAGE = (MARGIN_TOP - 50) // LINE_HEIGHT


def wrap(text, width):
    lines = []
    for paragraph in text.split("\n"):
        if not paragraph.strip():
            lines.append("")
            continue
        words = paragraph.split(" ")
        cur = ""
        for w in words:
            trial = (cur + " " + w).strip()
            if len(trial) > width and cur:
                lines.append(cur)
                cur = w
            else:
                cur = trial
        lines.append(cur)
    return lines


def pdf_escape(s):
    return s.replace("\\", r"\\").replace("(", r"\(").replace(")", r"\)")


def build_content_stream(lines):
    parts = ["BT", "/F1 10 Tf", "{} {} Td".format(MARGIN_LEFT, MARGIN_TOP)]
    first = True
    for line in lines:
        if not first:
            parts.append("0 {} Td".format(-LINE_HEIGHT))
        first = False
        parts.append("({}) Tj".format(pdf_escape(line)))
    parts.append("ET")
    return "\n".join(parts).encode("latin-1")


def main():
    all_lines = wrap(HANDBOOK_TEXT, MAX_CHARS)
    pages = [all_lines[i:i + LINES_PER_PAGE] for i in range(0, len(all_lines), LINES_PER_PAGE)] or [[]]

    objects = {}  # obj_num -> bytes (without "N 0 obj" wrapper, we add that when serializing)
    catalog_num = 1
    pages_num = 2
    font_num = 3
    next_num = 4

    page_nums = []
    content_nums = []
    for page_lines in pages:
        page_nums.append(next_num)
        next_num += 1
        content_nums.append(next_num)
        next_num += 1

    objects[catalog_num] = "<< /Type /Catalog /Pages {} 0 R >>".format(pages_num).encode("latin-1")
    kids = " ".join("{} 0 R".format(n) for n in page_nums)
    objects[pages_num] = "<< /Type /Pages /Kids [{}] /Count {} >>".format(kids, len(page_nums)).encode("latin-1")
    objects[font_num] = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"

    for page_lines, page_num, content_num in zip(pages, page_nums, content_nums):
        stream = build_content_stream(page_lines)
        objects[page_num] = (
            "<< /Type /Page /Parent {} 0 R /MediaBox [0 0 {} {}] "
            "/Resources << /Font << /F1 {} 0 R >> >> /Contents {} 0 R >>"
        ).format(pages_num, PAGE_WIDTH, PAGE_HEIGHT, font_num, content_num).encode("latin-1")
        objects[content_num] = (
            "<< /Length {} >>\nstream\n".format(len(stream)).encode("latin-1")
            + stream + b"\nendstream"
        )

    # ---- serialize ----
    buf = bytearray()
    buf += b"%PDF-1.4\n"
    offsets = {}
    for num in sorted(objects):
        offsets[num] = len(buf)
        buf += "{} 0 obj\n".format(num).encode("latin-1")
        buf += objects[num]
        buf += b"\nendobj\n"

    xref_offset = len(buf)
    max_num = max(objects)
    buf += "xref\n0 {}\n".format(max_num + 1).encode("latin-1")
    buf += b"0000000000 65535 f \n"
    for num in range(1, max_num + 1):
        buf += "{:010d} 00000 n \n".format(offsets[num]).encode("latin-1")

    buf += "trailer\n<< /Size {} /Root {} 0 R >>\n".format(max_num + 1, catalog_num).encode("latin-1")
    buf += "startxref\n{}\n%%EOF".format(xref_offset).encode("latin-1")

    os.makedirs(os.path.dirname(OUT_PATH), exist_ok=True)
    with open(OUT_PATH, "wb") as f:
        f.write(buf)
    print("Wrote {} ({} bytes, {} page(s))".format(OUT_PATH, len(buf), len(pages)))


if __name__ == "__main__":
    main()
