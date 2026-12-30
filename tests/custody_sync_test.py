"""v1.49: المزامنة اللحظية للعهدة الشخصية (ورقة عهدة_شخصية → personal_custody عبر sync_personal_custody ودالة cost-sync). بيانات وهمية فقط.
يتحقق من: قراءة الورقة (العناوين في الصف 4، تجاهل جدول الملخص O-W، الصفوف بلا «م» أو بلا مبلغ)، إضافة الجديد، عدم تكرار غير المتغير،
تحديث المعدّل، أرشفة المحذوف بلا حذف (واسترجاعه)، حماية الملف الناقص، عدم المساس بما بعد آخر رقم أو بصفوف الموقع، الربط بالسيارة باللوحة،
ومنع الزائر. Usage: python3 -I custody_sync_test.py OUTDIR   (fresh fleet_ui)"""
import sys, os, json, subprocess, datetime
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.abspath(os.path.join(HERE, '..'))
problems, passed = [], []
def ok(c, m): (passed if c else problems).append(m)
def sql(q): return subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-c', q], capture_output=True, text=True).stdout.strip()

import openpyxl
d = datetime.datetime
wb = openpyxl.Workbook(); ws = wb.active; ws.title = 'عهدة_شخصية'
ws['A1'] = 'سجل العهدة الشخصية'; ws['A2'] = 'تعليمات'
ws.append([]); ws.append([])  # rows 3,4 -> overwritten below
hdr = ['م', 'رقم العهدة', 'التاريخ', 'صاحب العهدة', 'المشروع', 'رقم اللوحة', 'البيان', 'نوع الحركة', 'المبلغ', 'رقم المستند', 'مسجلة في', 'ملاحظات', 'الرصيد']
for i, h in enumerate(hdr): ws.cell(row=4, column=i + 1, value=h)
data = [[1, 1, d(2026, 10, 1), 'اختبار أ', None, None, 'استلام عهدة', 'استلام عهدة', 1000, None, None, None, 1000],
        [2, 1, d(2026, 10, 2), 'اختبار أ', 'مشروع 1', 1234, 'بنزين', 'صرف', 100.5, 'F-1', 'لا', 'ملاحظة', 899.5],
        [3, 1, d(2026, 10, 3), 'اختبار أ', 'مشروع 1', 'غير محدد', 'قطعة', 'صرف', 50, 'F-2', 'لا', None, 849.5],
        [None, None, None, None, None, None, 'صف بدون رقم', 'صرف', 77],         # بلا «م» يُتجاهل
        [4, 1, d(2026, 10, 4), 'اختبار أ', 'مشروع 2', 8888, 'بدون مبلغ', 'صرف', None]]  # بلا مبلغ يُتجاهل
for i, r in enumerate(data): 
    for j, v in enumerate(r): ws.cell(row=5 + i, column=j + 1, value=v)
ws['O4'] = 'ملخص'; ws['P5'] = 12345; ws['O5'] = 'جدول جانبي'   # لا يجب أن يُقرأ
xl = os.path.join(OUT, 'custody_fake.xlsx'); wb.save(xl)
js = """import { readFileSync } from 'node:fs';
const { unzip } = await import(process.argv[2] + '/supabase/functions/cost-sync/zip.js');
const { sheetsFromZip, custodyRowsFromSheets } = await import(process.argv[2] + '/supabase/functions/cost-sync/rows.js');
const b = readFileSync(process.argv[3]); const z = await unzip(b.buffer.slice(b.byteOffset, b.byteOffset + b.length));
console.log(JSON.stringify(custodyRowsFromSheets(sheetsFromZip(z))));"""
jf = os.path.join(OUT, 'cust.mjs'); open(jf, 'w').write(js)
res = json.loads(subprocess.run(['node', jf, ROOT, xl], capture_output=True, text=True).stdout or '{}')
rows = res.get('rows', [])
ok(res.get('sheets') == ['عهدة_شخصية'], 'sheet found')
ok([r['source_row'] for r in rows] == [1, 2, 3], f"3 data rows read (no seq / no amount skipped, side table ignored): {[r['source_row'] for r in rows]}")
ok(rows and rows[1]['plate'] == '1234' and rows[1]['amount'] == 100.5 and rows[1]['doc_no'] == 'F-1' and rows[1]['date'] == '2026-10-02', 'fields mapped (plate, amount, doc_no, date)')
ok(open(os.path.join(ROOT, 'web/js/cost-rows.js'), encoding='utf-8').read() == open(os.path.join(ROOT, 'supabase/functions/cost-sync/rows.js'), encoding='utf-8').read(), 'rows.js copies identical')
ok('sync_personal_custody' in open(os.path.join(ROOT, 'supabase/functions/cost-sync/index.ts'), encoding='utf-8').read(), 'cost-sync function calls sync_personal_custody')

SH = 'عهدة_شخصية'
sql(f"delete from personal_custody where source_sheet in ('{SH}','الموقع')")
vid = sql("select id from vehicles where regexp_replace(plate_no,'\\D','','g')='1234' limit 1")
ok(bool(vid), 'test vehicle 1234 exists')
# صف من الموقع (لا تلمسه المزامنة) وصف بعد آخر رقم في Excel
sql("insert into personal_custody (source_sheet, source_row, entry_date, holder, movement_type, amount) values ('الموقع', 900001, '2026-10-05', 'من الموقع', 'صرف', 10)")
sql(f"insert into personal_custody (source_sheet, source_row, entry_date, holder, movement_type, amount) values ('{SH}', 50, '2026-10-06', 'بعد آخر رقم', 'صرف', 20)")
def run(rs, sheets="array['عهدة_شخصية']", dry='false'):
    f = os.path.join(OUT, 'c.sql'); open(f, 'w').write("select sync_personal_custody($j$" + json.dumps(rs, ensure_ascii=False) + f"$j$::jsonb, {sheets}, {dry});")
    return json.loads(subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-f', f], capture_output=True, text=True).stdout.strip())
r = run(rows, dry='true'); ok(r['new'] == 3 and r['dry'] and sql(f"select count(*) from personal_custody where source_sheet='{SH}' and source_row<10") == '0', 'dry run writes nothing')
r = run(rows); ok(r['new'] == 3 and r['archived'] == 0, f'first sync adds 3 ({r})')
ok(sql(f"select vehicle_id::text from personal_custody where source_sheet='{SH}' and source_row=2") == vid, 'plate 1234 linked to its vehicle id')
ok(sql(f"select count(*) from personal_custody where source_sheet='{SH}' and source_row=3 and vehicle_id is null") == '1', 'plate «غير محدد» not linked')
r = run(rows); ok(r['new'] == 0 and r['updated'] == 0 and r['unchanged'] == 3, f'second sync changes nothing ({r})')
ch = [dict(x) for x in rows]; ch[2]['amount'] = 120; ch[2]['doc_no'] = 'F-1B'
r = run(ch); ok(r['updated'] == 1 and sql(f"select count(*) from personal_custody where source_sheet='{SH}' and source_row=3 and amount=120 and doc_no='F-1B'") == '1', f'edited row updated ({r})')
ok(sql(f"select vehicle_id::text from personal_custody where source_sheet='{SH}' and source_row=2") == vid, 'vehicle link kept (row 2 unchanged)')
r = run([x for x in ch if x['source_row'] != 2]); ok(r['archived'] == 1 and sql(f"select is_active::text from personal_custody where source_sheet='{SH}' and source_row=2") == 'false', f'row removed from Excel is archived ({r})')
ok(sql(f"select count(*) from personal_custody where source_sheet='{SH}' and source_row=2") == '1', 'archived row still in table (no delete)')
ok(sql(f"select is_active::text from personal_custody where source_sheet='{SH}' and source_row=50") == 'true', 'row above last Excel number untouched')
ok(sql("select is_active::text from personal_custody where source_sheet='الموقع'") == 'true', 'site-entered rows untouched')
r = run(ch); ok(r['restored'] == 1 and sql(f"select is_active::text from personal_custody where source_sheet='{SH}' and source_row=2") == 'true', f'returning row restored ({r})')
# ملف ناقص: لا أرشفة
sql(f"insert into personal_custody (source_sheet, source_row, entry_date, holder, movement_type, amount) select '{SH}', g, '2026-10-07', 'x', 'صرف', 1 from generate_series(10,29) g")
r = run(ch[:1]); ok(r['archive_skipped_partial_file'] and sql(f"select count(*) from personal_custody where source_sheet='{SH}' and is_active") == '24', f'partial file archives nothing ({r})')
# الزائر غير المسجل ممنوع
anon = subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-X', '-q', '-At', '-d', 'fleet_ui', '-c', "set role anon; select sync_personal_custody('[]'::jsonb, null, true)"], capture_output=True, text=True)
ok('permission denied' in (anon.stderr or '').lower(), 'anon cannot run sync_personal_custody')
sql(f"delete from personal_custody where source_sheet in ('{SH}','الموقع') and (source_row>=10 or holder in ('من الموقع','بعد آخر رقم'))")
for m in passed: print('ok  ', m)
for m in problems: print('FAIL', m)
print(f'PASS {len(passed)} FAIL {len(problems)}')
