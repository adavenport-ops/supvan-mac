#!/usr/bin/env python3
"""Regenerate Tests/SupvanLabelsTests/Fixtures/*.xlsx and the inflate vectors.

assets.xlsx: written by openpyxl (deflate, shared strings, date styles, booleans).
handmade.xlsx: hand-written SpreadsheetML covering what openpyxl doesn't emit:
cached formula values, inline strings, the 1904 date system, rich text with
phonetic runs, sparse cells, a stored (uncompressed) entry, entities.
inflate.*: one text compressed at zlib levels 0, 1 and 9 (raw deflate).
Run: python3 -I scripts/gen-xlsx-fixtures.py
"""
import datetime, pathlib, zipfile, zlib

out = pathlib.Path(__file__).resolve().parent.parent / "Tests/SupvanLabelsTests/Fixtures"
out.mkdir(parents=True, exist_ok=True)

import openpyxl
wb = openpyxl.Workbook()
ws = wb.active
ws.title = "Assets"
ws.append(["name", "asset", "count", "bought", "active"])
ws.append(["MacBook Pro 14", "A-0042", 3, datetime.date(2026, 12, 6), True])
ws.append(["Dell U2723QE", "A-0107", 2.5, datetime.datetime(2025, 1, 31, 14, 30), False])
ws.append([])
ws.append(["Ünïcode & <tags>", "A-0200", 1000000, datetime.date(1999, 12, 31), True])
food = wb.create_sheet("Food")
food.append([None])
food.append(["item", "use_by"])
food.append(["Beef chilli", datetime.date(2027, 3, 6)])
wb.properties.creator = "fixtures"
wb.properties.created = wb.properties.modified = datetime.datetime(2026, 1, 1)
wb.save(out / "assets.xlsx")

W = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
NS = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"'
parts = {
    "[Content_Types].xml": W + '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>',
    "xl/workbook.xml": W + f'<workbook {NS}><workbookPr date1904="1"/><sheets><sheet name="Labels" sheetId="1" r:id="rId1"/></sheets></workbook>',
    "xl/_rels/workbook.xml.rels": W + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="/xl/worksheets/sheet1.xml"/></Relationships>',
    "xl/sharedStrings.xml": W + f'<sst {NS} count="3" uniqueCount="3"><si><t>label</t></si><si><r><t>Rich </t></r><r><rPr><b/></rPr><t xml:space="preserve">text </t></r><rPh sb="0" eb="1"><t>IGNORED</t></rPh></si><si><t>qty</t></si></sst>',
    "xl/styles.xml": W + f'<styleSheet {NS}><numFmts count="1"><numFmt numFmtId="164" formatCode="yyyy\\-mm\\-dd;@"/></numFmts><cellXfs count="3"><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="10"/></cellXfs></styleSheet>',
    "xl/worksheets/sheet1.xml": W + f'''<worksheet {NS}><sheetData>
<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>2</v></c><c r="D1" t="inlineStr"><is><t>when</t></is></c></row>
<row r="2"><c r="A2" t="s"><v>1</v></c><c r="B2"><f>1+1</f><v>2</v></c><c r="D2" s="1"><v>0</v></c></row>
<row r="3"><c r="A3" t="str"><f>"A"&amp;"B"</f><v>AB &amp; &#x263A;</v></c><c r="B3" s="2"><v>0.25</v></c><c r="D3" s="1"><v>45631</v></c></row>
<row r="5"><c r="A5" t="b"><v>1</v></c><c r="B5" t="e"><v>#N/A</v></c></row>
</sheetData></worksheet>''',
}
with zipfile.ZipFile(out / "handmade.xlsx", "w") as z:
    for name, text in parts.items():
        method = zipfile.ZIP_STORED if name.endswith("rels") else zipfile.ZIP_DEFLATED
        info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = method
        z.writestr(info, text.encode())

text = "".join(f"line {i:05d}: {'label ' * (i % 7)}{chr(65 + i % 26) * (i % 13)}\n" for i in range(900)).encode()
(out / "inflate.txt").write_bytes(text)
for level in (0, 1, 9):
    c = zlib.compressobj(level, zlib.DEFLATED, -15)
    (out / f"inflate-{level}.deflate").write_bytes(c.compress(text) + c.flush())
print("wrote", sorted(p.name for p in out.iterdir()))
