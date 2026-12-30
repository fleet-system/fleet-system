-- 0040: one row per farm / site (owner request 2026/12/30: everything of a farm in one place): vehicles, warehouses and stock,
-- assets, open warehouse requests and the farm cost (maintenance, oil, tires, batteries from cost_lines, purchase orders, warehouse issues).
-- Read only view (security_invoker: the caller's own permissions apply). No table changes. ASCII only. Safe to run again.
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
  (select coalesce(sum(po.total), 0) from purchase_orders po where po.is_active and po.status in ('approved','paid')
      and po.cost_center is not null and btrim(po.cost_center) <> '' and lower(po.cost_center) like '%' || lower(s.name) || '%') as purchase_orders_total,
  (select coalesce(sum(m.qty * coalesce(m.unit_cost, i.last_cost, 0)), 0) from wh_movements m join wh_items i on i.id = m.item_id
      where m.site_id = s.id and m.mv_type = 'issue'
        and not exists (select 1 from wh_movements r where r.reverses_id = m.id)) as warehouse_issues_cost,
  (select coalesce(sum(st.qty * coalesce(i.last_cost, 0)), 0) from wh_stock st join wh_items i on i.id = st.item_id
      join wh_locations l on l.id = st.location_id join wh_warehouses w on w.id = l.warehouse_id where w.site_id = s.id) as stock_value
from sites s left join companies c on c.id = s.company_id;
grant select on v_farm_summary to authenticated;
select 'FARM_SUMMARY_OK' as result;
