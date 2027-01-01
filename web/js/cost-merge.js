// 1.53: دمج التكاليف لكل فاتورة مرة واحدة (لوحة التحكم والتقارير).
// المصدر الأساس cost_lines (صيانة/زيت/كفرات/بطاريات من Excel)، وسجلات جدولي الزيت والصيانة القديمة (v_expenses) لا تُحسب
// إن كان رقم فاتورتها موجوداً في cost_lines. الحوادث والسكن والطعام تبقى كما هي من v_expenses.
const MAP = { oil: 'oil_change', maintenance: 'maintenance', tires: 'tires', batteries: 'batteries' };

// vexp: صفوف v_expenses؛ legacy: [{id, invoice_no}] من oil_changes وmaintenance؛ lines: cost_lines الفعّالة؛
// vehInfo(vehicle_id) => {site_id, site_company_id} أو null
export function mergeCosts(vexp, legacy, lines, vehInfo = () => null) {
  const inv = new Set(lines.map((x) => String(x.invoice_no || '').trim()).filter(Boolean));
  const dup = new Set(legacy.filter((r) => r.invoice_no && inv.has(String(r.invoice_no).trim())).map((r) => r.id));
  const kept = vexp.filter((x) => !((x.category === 'oil_change' || x.category === 'maintenance') && dup.has(x.record_id)));
  const added = lines.filter((x) => x.line_date && MAP[x.category]).map((x) => {
    const v = (x.vehicle_id && vehInfo(x.vehicle_id)) || {};
    return { category: MAP[x.category], record_id: x.id, ref_no: x.invoice_no || null, expense_date: x.line_date, vehicle_id: x.vehicle_id || null,
      site_id: v.site_id || null, site_company_id: v.site_company_id || null, total: Number(x.amount) || 0, subtotal: Number(x.amount) || 0, vat_amount: 0, payment_status: x.payment_status || null };
  });
  return kept.concat(added);
}
