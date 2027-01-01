-- 0042: warehouse additions (owner request 2027/01/01, "all five additions").
--  * wh_po_receive(): goods of an approved / paid purchase order enter a section as a normal 'receipt' movement
--    (ref_type purchase_order). Needs admin or edit. The unit cost is required and becomes the item's last cost.
--  * wh_po_unreceive(): undo such a receipt with a reversal movement (admin or approve_maintenance, reason required).
--  * wh_po_list(): what the warehouse keeper needs from a purchase order; the total only with invoices / approve_maintenance.
--  * v_farm_summary: a purchase order received into stock is counted once (when the goods are issued), not twice.
--  * attachments: accepts an item photo (entity_type wh_item, category item_photo).
-- No table or column is added and no row changes. ASCII only. Safe to run more than once.
-- =====================================================================
create or replace function wh_po_receive(p_po uuid, p_item uuid, p_batch uuid, p_to uuid, p_qty numeric, p_cost numeric, p_note text default null, p_key text default null)
returns wh_movements language plpgsql security definer set search_path = public as $$
declare po purchase_orders; m wh_movements; old wh_movements;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_key is not null then
    select * into old from wh_movements where idem_key = p_key;
    if old.id is not null then
      if old.ref_type is distinct from 'purchase_order' or old.ref_id is distinct from p_po then raise exception 'BAD_KEY'; end if;
      return old;
    end if;
  end if;
  select * into po from purchase_orders where id = p_po for share;
  if po.id is null or not po.is_active then raise exception 'PO_NOT_FOUND'; end if;
  if po.status not in ('approved', 'paid') then raise exception 'PO_NOT_APPROVED'; end if;
  if p_to is null then raise exception 'BAD_LOCATION'; end if;
  if p_cost is null or p_cost < 0 then raise exception 'COST_REQUIRED'; end if;
  m := _wh_post('receipt', p_item, p_batch, null, p_to, p_qty, p_cost, coalesce(nullif(trim(p_note), ''), po.po_no), 'purchase_order', po.id, null, null, p_key);
  update wh_items set last_cost = round(p_cost, 2), updated_at = now() where id = p_item and last_cost is distinct from round(p_cost, 2);
  return m;
end $$;

create or replace function wh_po_unreceive(p_id uuid, p_reason text, p_key text default null)
returns wh_movements language plpgsql security definer set search_path = public as $$
declare o wh_movements;
begin
  if not (is_admin() or has_perm_text('approve_maintenance')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  select * into o from wh_movements where id = p_id;
  if o.id is null or o.mv_type <> 'receipt' or o.ref_type is distinct from 'purchase_order' then raise exception 'NOT_FOUND'; end if;
  perform pg_advisory_xact_lock(hashtext('wh_rev:' || o.id::text));
  if exists (select 1 from wh_movements where reverses_id = o.id) then raise exception 'ALREADY_REVERSED'; end if;
  return _wh_post('reversal', o.item_id, o.batch_id, o.to_location_id, null, o.qty, o.unit_cost, p_reason, 'purchase_order', o.ref_id, null, null, p_key, null, o.id);
end $$;

create or replace function wh_po_list(p_id uuid default null)
returns table (id uuid, po_no text, po_date date, company text, supplier_name text, cost_center text, status text, total numeric, received_value numeric, received_lines bigint)
language plpgsql stable security definer set search_path = public as $$
declare money boolean := is_admin() or has_perm('invoices') or has_perm_text('approve_maintenance');
begin
  if not (money or _wh_can_write()) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  return query
  select p.id, p.po_no, p.po_date, p.company, p.supplier_name, p.cost_center, p.status, case when money then p.total end,
         case when money then coalesce(r.v, 0) end, coalesce(r.n, 0)
    from purchase_orders p
    left join lateral (select sum(m.qty * coalesce(m.unit_cost, 0)) as v, count(*) as n from wh_movements m
                        where m.ref_type = 'purchase_order' and m.ref_id = p.id and m.mv_type = 'receipt'
                          and not exists (select 1 from wh_movements x where x.reverses_id = m.id)) r on true
   where p.is_active and p.status in ('approved', 'paid') and (p_id is null or p.id = p_id)
   order by p.po_seq desc limit 300;
end $$;

revoke execute on function wh_po_receive(uuid, uuid, uuid, uuid, numeric, numeric, text, text) from public, anon;
revoke execute on function wh_po_unreceive(uuid, text, text) from public, anon;
revoke execute on function wh_po_list(uuid) from public, anon;
grant execute on function wh_po_receive(uuid, uuid, uuid, uuid, numeric, numeric, text, text) to authenticated;
grant execute on function wh_po_unreceive(uuid, text, text) to authenticated;
grant execute on function wh_po_list(uuid) to authenticated;

create or replace view v_farm_summary with (security_invoker = true) as
select s.id as site_id, s.name as site_name, s.company_id, c.name as company_name, s.is_active,
  (select count(*) from vehicles v where v.site_id = s.id and v.deleted_at is null) as vehicles_total,
  (select count(*) from vehicles v where v.site_id = s.id and v.deleted_at is null and v.op_status = 'working') as vehicles_working,
  (select count(*) from wh_warehouses w where w.site_id = s.id and w.is_active) as warehouses,
  (select count(*) from wh_assets a where a.site_id = s.id and a.is_active) as assets_total,
  (select count(*) from wh_assets a where a.site_id = s.id and a.is_active and a.status = 'assigned') as assets_assigned,
  (select count(*) from wh_requests r where r.site_id = s.id and r.status in ('submitted','approved','issued')) as open_requests,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'maintenance'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_maintenance,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'oil'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_oil,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'tires'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_tires,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'batteries'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_batteries,
  (select coalesce(sum(greatest(po.total - coalesce((select sum(rm.qty * coalesce(rm.unit_cost, 0)) from wh_movements rm
        where rm.ref_type = 'purchase_order' and rm.ref_id = po.id and rm.mv_type = 'receipt'
          and not exists (select 1 from wh_movements rx where rx.reverses_id = rm.id)), 0), 0)), 0) from purchase_orders po where po.is_active and po.status in ('approved','paid')
      and po.cost_center is not null and btrim(po.cost_center) <> '' and lower(po.cost_center) like '%' || lower(s.name) || '%') as purchase_orders_total,
  (select coalesce(sum(m.qty * coalesce(m.unit_cost, i.last_cost, 0)), 0) from wh_movements m join wh_items i on i.id = m.item_id
      where m.site_id = s.id and m.mv_type = 'issue'
        and not exists (select 1 from wh_movements r where r.reverses_id = m.id)) as warehouse_issues_cost,
  (select coalesce(sum(st.qty * coalesce(i.last_cost, 0)), 0) from wh_stock st join wh_items i on i.id = st.item_id
      join wh_locations l on l.id = st.location_id join wh_warehouses w on w.id = l.warehouse_id where w.site_id = s.id) as stock_value
from sites s left join companies c on c.id = s.company_id;
grant select on v_farm_summary to authenticated;
revoke all on v_farm_summary from anon;
revoke insert, update, delete, truncate, references, trigger on v_farm_summary from authenticated;

alter table attachments drop constraint if exists attachments_entity_type_check;
alter table attachments add constraint attachments_entity_type_check check (entity_type in (
  'vehicle','employee','document','authorization','oil_change','maintenance',
  'accident','handover','housing_maintenance','food_supply','maintenance_request','wh_item'));
alter table attachments drop constraint if exists attachments_category_check;
alter table attachments add constraint attachments_category_check check (category in (
  'oil_invoice','maintenance_invoice','repair_photo','accident_photo','accident_invoice',
  'handover_photo_before','handover_photo_after','handover_signed_form',
  'vehicle_photo','document_image','authorization_image',
  'housing_invoice','food_invoice','other','fault_photo','technical_report','item_photo'));

-- the daily phone alert (edge function "push") reads these with the server role
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant select on v_wh_item_totals, v_wh_balance, wh_items, wh_stock, wh_locations, wh_batches to service_role;
  end if;
end $$;
select 'WAREHOUSE_PO_PHOTO_OK' as result;
