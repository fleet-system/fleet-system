-- Purchase order receiving, item photos and the farm cost rule (0042). Fake data only. Run on fleet_ui after reset_ui_db.sh.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
create schema if not exists wtst; grant usage on schema wtst to authenticated;
create or replace function wtst.ok(cond boolean, msg text) returns void language plpgsql as $$
begin if cond is distinct from true then raise exception 'FAIL: %', msg; end if; raise notice 'PASS: %', msg; end $$;
create or replace function wtst.fails(cmd text, pattern text, msg text) returns void language plpgsql as $$
begin
  begin execute cmd; exception when others then
    if sqlerrm ilike '%' || pattern || '%' then raise notice 'PASS: % (refused: %)', msg, left(sqlerrm, 80); return; end if;
    raise exception 'FAIL: % - unexpected error: %', msg, sqlerrm; end;
  raise exception 'FAIL: % - was not refused', msg;
end $$;
create temp table l(k text primary key, v uuid); grant all on l to authenticated;
create or replace function wtst.v(x text) returns uuid language sql as $$ select v from l where k = x $$;
grant execute on all functions in schema wtst to authenticated;
insert into l select 'site', id from sites where is_active order by name limit 1;
-- a keeper (view + edit only) from an existing non admin user, and a viewer
insert into l select 'viewer', user_id from profiles p where not is_admin and is_active and not exists (select 1 from user_permissions u where u.user_id = p.user_id and u.permission::text in ('edit','invoices','approve_maintenance')) limit 1;
do $$ begin if wtst.v('viewer') is null then raise exception 'FAIL: no viewer in the seed'; end if; end $$;
insert into purchase_orders (company, supplier_name, cost_center, total, status) values
  ('rawa', 'S1', (select name from sites where id = wtst.v('site')), 1000, 'approved'), ('rawa', 'S2', null, 50, 'draft'), ('fahad', 'S3', null, 70, 'paid');
insert into purchase_orders (company, supplier_name, total, status, is_active) values ('rawa', 'S4', 10, 'approved', false);
insert into l select lower(supplier_name), id from purchase_orders where supplier_name in ('S1','S2','S3','S4');
set role authenticated;
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';
select wh_warehouse_save(null,'P WH',(select company_id from sites where id = wtst.v('site')),wtst.v('site'),null,null,null,null);
select wh_location_save(null,(select id from wh_warehouses where name='P WH'),null,'A1','Sec','section',false,false,null,null);
select wh_item_save(null,'Feed',null,null,'bag',10,0,false,false,null,null);
insert into l select 'loc', id from wh_locations where code='A1'; insert into l select 'it', id from wh_items where name='Feed';
create temp table f as select purchase_orders_total as po, warehouse_issues_cost as iss from v_farm_summary where site_id = wtst.v('site');
select wtst.ok((select po from f) = 1000, 'before receiving the farm carries the whole order');
select wtst.fails($q$select wh_po_receive(wtst.v('s2'),wtst.v('it'),null,wtst.v('loc'),1,1)$q$, 'PO_NOT_APPROVED', 'draft order cannot be received');
select wtst.fails($q$select wh_po_receive(wtst.v('s4'),wtst.v('it'),null,wtst.v('loc'),1,1)$q$, 'PO_NOT_FOUND', 'archived order cannot be received');
select wtst.fails($q$select wh_po_receive(wtst.v('s1'),wtst.v('it'),null,wtst.v('loc'),1,null)$q$, 'COST_REQUIRED', 'unit cost is required');
select wtst.fails($q$select wh_po_receive(wtst.v('s1'),wtst.v('it'),null,null,1,1)$q$, 'BAD_LOCATION', 'section is required');
select wtst.fails($q$select wh_po_receive(wtst.v('s1'),wtst.v('it'),null,wtst.v('loc'),0,1)$q$, 'BAD_QTY', 'zero quantity refused');
insert into l select 'm', (wh_po_receive(wtst.v('s1'),wtst.v('it'),null,wtst.v('loc'),20,15.5,null,'po-k1')).id;
select wtst.ok((wh_po_receive(wtst.v('s1'),wtst.v('it'),null,wtst.v('loc'),20,15.5,null,'po-k1')).id = wtst.v('m') and (select sum(qty) from wh_stock where item_id = wtst.v('it')) = 20, 'retry with the same key does not add stock twice');
select wtst.fails($q$select wh_po_receive(wtst.v('s3'),wtst.v('it'),null,wtst.v('loc'),20,15.5,null,'po-k1')$q$, 'BAD_KEY', 'a key of another order is refused');
select wtst.ok((select ref_type = 'purchase_order' and ref_id = wtst.v('s1') and mv_type = 'receipt' and reason like 'PO-%' from wh_movements where id = wtst.v('m')), 'movement is linked to the order');
select wtst.ok((select last_cost from wh_items where id = wtst.v('it')) = 15.5, 'unit cost becomes the last cost');
select wtst.ok((select received_value = 310 and received_lines = 1 and total = 1000 from wh_po_list(wtst.v('s1'))), 'list shows received value');
select wtst.ok((select count(*) from wh_po_list()) = 2, 'only active approved / paid orders are listed');
select wtst.ok((select purchase_orders_total = 690 and stock_value >= 310 from v_farm_summary where site_id = wtst.v('site')), 'received goods leave the order cost');
select wh_move('issue',wtst.v('it'),null,wtst.v('loc'),null,20,null,'use',null,wtst.v('site'),'iss-k1');
select wtst.ok((select purchase_orders_total + warehouse_issues_cost = 1000 + (select iss from f) from v_farm_summary where site_id = wtst.v('site')), 'after issuing everything the farm total is the order once, not twice');
select wtst.fails($q$select wh_po_unreceive(wtst.v('m'),'x')$q$, 'INSUFFICIENT_STOCK', 'cannot undo a receipt already issued');
select wh_reverse((select id from wh_movements where idem_key='iss-k1'),'back');
select wtst.fails($q$select wh_reverse(wtst.v('m'),'x')$q$, 'USE_DOCUMENT_REVERSAL', 'generic reversal still refuses document movements');
select wtst.fails($q$select wh_po_unreceive(wtst.v('m'),' ')$q$, 'REASON_REQUIRED', 'undo needs a reason');
select wh_po_unreceive(wtst.v('m'),'wrong qty','po-k2');
select wtst.fails($q$select wh_po_unreceive(wtst.v('m'),'again')$q$, 'ALREADY_REVERSED', 'undo only once');
select wtst.ok((select coalesce(sum(qty),0) from wh_stock where item_id = wtst.v('it')) = 0 and (select received_value = 0 and received_lines = 0 from wh_po_list(wtst.v('s1'))), 'undo takes the stock out and clears the received value');
select wtst.ok((select purchase_orders_total from v_farm_summary where site_id = wtst.v('site')) = 1000, 'undo returns the order cost');
select wtst.ok((select count(*) from wh_verify()) = 0, 'balances equal the ledger');
-- item photo row
insert into attachments (entity_type, entity_id, category, file_name, storage_path) values ('wh_item', wtst.v('it'), 'item_photo', 'a.jpg', 'wh_item/x/a.jpg');
select wtst.ok((select count(*) from attachments where entity_type='wh_item') = 1, 'item photo attachment accepted');
select wtst.fails($q$insert into attachments (entity_type, entity_id, category, file_name, storage_path) values ('nope', gen_random_uuid(), 'item_photo', 'a', 'b')$q$, 'check', 'unknown entity type still refused');
-- permissions
reset role;
do $$ begin perform set_config('request.jwt.claim.sub', wtst.v('viewer')::text, false); end $$;
set role authenticated;
select wtst.fails($q$select wh_po_receive(wtst.v('s1'),wtst.v('it'),null,wtst.v('loc'),1,1)$q$, 'PERMISSION_DENIED', 'viewer cannot receive');
select wtst.fails($q$select wh_po_unreceive(wtst.v('m'),'x')$q$, 'PERMISSION_DENIED', 'viewer cannot undo');
select wtst.fails($q$select * from wh_po_list()$q$, 'PERMISSION_DENIED', 'viewer cannot list orders');
reset role;
insert into user_permissions(user_id, permission) select wtst.v('viewer'), 'edit' on conflict do nothing;
set role authenticated;
select wtst.ok((select count(*) = 2 and count(total) = 0 and count(received_value) = 0 from wh_po_list()), 'keeper sees the orders without amounts');
select wtst.ok((select count(*) from purchase_orders) = 0, 'keeper still cannot read purchase orders directly');
select wtst.ok((wh_po_receive(wtst.v('s3'),wtst.v('it'),null,wtst.v('loc'),2,5)).id is not null, 'keeper receives a paid order');
reset role;
