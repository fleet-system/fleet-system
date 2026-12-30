-- Warehouse phase 1 (0033): database rules. Fake data only. Run on fleet_ui after reset_ui_db.sh + 0033 applied.
\set ON_ERROR_STOP 1
set client_min_messages = notice;
create schema if not exists wtst;
grant usage on schema wtst to authenticated;
create or replace function wtst.ok(cond boolean, msg text) returns void language plpgsql as $$
begin
  if cond is distinct from true then raise exception 'FAIL: %', msg; end if;
  raise notice 'PASS: %', msg;
end $$;
create or replace function wtst.fails(cmd text, pattern text, msg text) returns void language plpgsql as $$
begin
  begin execute cmd;
  exception when others then
    if sqlerrm ilike '%' || pattern || '%' then raise notice 'PASS: % (refused: %)', msg, left(sqlerrm, 80); return; end if;
    raise exception 'FAIL: % - unexpected error: %', msg, sqlerrm;
  end;
  raise exception 'FAIL: % - was not refused', msg;
end $$;
grant execute on all functions in schema wtst to authenticated;
create temp table ids(k text primary key, v uuid); grant all on ids to authenticated;
insert into ids select 'co1', id from companies order by name limit 1;
insert into ids select 'site1', id from sites where company_id = (select v from ids where k='co1') limit 1;
insert into ids select 'co2', id from companies where id <> (select v from ids where k='co1') limit 1;

set role authenticated;
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';
select wtst.ok((select id from wh_warehouse_save(null, 'Test WH', (select v from ids where k='co1'), (select v from ids where k='site1'), 'addr', 26.5, 44.4, null)) is not null, 'warehouse created');
select wtst.ok((select code from wh_warehouses where name='Test WH') = 'WH-001', 'warehouse code WH-001');
select wtst.fails($$select wh_warehouse_save(null, 'Test WH', (select v from ids where k='co1'), null, null, null, null, null)$$, 'NAME_EXISTS', 'duplicate warehouse name refused');
select wtst.fails($$select wh_warehouse_save(null, 'WH2', null, null, null, null, null, null)$$, 'COMPANY_REQUIRED', 'company is required');
select wtst.fails($$select wh_warehouse_save(null, 'WH3', (select v from ids where k='co2'), (select v from ids where k='site1'), null, null, null, null)$$, 'SITE_NOT_IN_COMPANY', 'site must belong to the company');
select wtst.fails($$select wh_warehouse_save(null, 'WH4', (select v from ids where k='co1'), null, null, 95, 44, null)$$, 'wh_warehouses_lat', 'latitude range enforced');

select wtst.ok((select id from wh_location_save(null, (select id from wh_warehouses where name='Test WH'), null, 'a1', 'Section A', 'section', true, false, 30, null)) is not null, 'section created (code upper-cased)');
select wtst.ok((select barcode from wh_locations where code='A1') = 'WH-001-A1', 'location barcode = warehouse code + location code');
select wtst.ok((select id from wh_location_save(null, (select id from wh_warehouses where name='Test WH'), (select id from wh_locations where code='A1'), 'A1-S1', 'Shelf 1', 'shelf', false, false, null, null)) is not null, 'shelf under the section');
select wtst.fails($$select wh_location_save(null, (select id from wh_warehouses where name='Test WH'), null, 'A1', 'dup', 'section', false, false, null, null)$$, 'CODE_EXISTS', 'duplicate code in same warehouse refused');
select wtst.fails($$select wh_location_save(null, (select id from wh_warehouses where name='Test WH'), null, 'bad code', 'x', 'section', false, false, null, null)$$, 'BAD_CODE', 'bad code refused');
select wtst.ok((select id from wh_warehouse_save(null, 'Other WH', (select v from ids where k='co1'), null, null, null, null, null)) is not null, 'second warehouse');
select wtst.fails($$select wh_location_save(null, (select id from wh_warehouses where name='Other WH'), (select id from wh_locations where code='A1'), 'Z1', 'x', 'section', false, false, null, null)$$, 'BAD_PARENT', 'parent from another warehouse refused');
select wtst.ok((select id from wh_location_save((select id from wh_locations where code='A1'), null, null, 'CHANGED', 'Section A2', null, null, null, 15, null)) is not null, 'location updated');
select wtst.ok((select code||'|'||barcode||'|'||name from wh_locations where id=(select id from wh_locations where name='Section A2')) = 'A1|WH-001-A1|Section A2', 'code and barcode do not change on update');

select wtst.ok((select count(*) from wh_categories) = 3, 'three starting categories');
select wtst.ok((select id from wh_category_save(null, 'New cat')) is not null, 'category added');
select wtst.fails($$select wh_category_save(null, 'New cat')$$, 'NAME_EXISTS', 'duplicate category refused');

select wtst.ok((select id from wh_item_save(null, 'Item one', null, (select id from wh_categories limit 1), 'kg', 5, 20, false, true, 12.5, null)) is not null, 'item without barcode created');
select wtst.ok((select barcode = item_no and item_no = 'IT-000001' from wh_items where name='Item one'), 'auto barcode = item number');
select wtst.ok((select id from wh_item_save(null, 'Item two', '6281234567890', null, 'pcs', 0, 0, false, false, null, null)) is not null, 'item with supplier barcode');
select wtst.fails($$select wh_item_save(null, 'Item three', '6281234567890', null, 'pcs', 0, 0, false, false, null, null)$$, 'BARCODE_EXISTS', 'duplicate barcode refused');
select wtst.fails($$select wh_item_save(null, 'Item four', 'wh-001-a1', null, 'pcs', 0, 0, false, false, null, null)$$, 'BAD_BARCODE', 'item barcode cannot look like a location barcode');
select wtst.fails($$select wh_item_save(null, 'Item five', null, null, 'pcs', -1, 0, false, false, null, null)$$, 'wh_items_min_qty', 'negative min qty refused');
select wtst.ok((select barcode from wh_item_save((select id from wh_items where name='Item two'), 'Item two b', 'OTHER', null, 'pcs', 1, 2, false, false, 3, 'n')) = '6281234567890', 'item barcode does not change on update');

-- archive, never delete
select wtst.fails($$select wh_archive('warehouse', (select id from wh_warehouses where name='Test WH'), 'r')$$, 'HAS_ACTIVE_CHILDREN', 'warehouse with active locations cannot be archived');
select wtst.fails($$select wh_archive('location', (select id from wh_locations where code='A1'), 'r')$$, 'HAS_ACTIVE_CHILDREN', 'section with active shelf cannot be archived');
select wtst.fails($$select wh_archive('item', (select id from wh_items limit 1), '')$$, 'REASON_REQUIRED', 'reason required');
select wtst.ok((wh_archive('location', (select id from wh_locations where code='A1-S1'), 'moved') ->> 'is_active') = 'false', 'shelf archived');
select wtst.ok((select archive_reason from wh_locations where code='A1-S1') = 'moved', 'reason stored');
select wtst.ok((select count(*) from wh_locations where code='A1-S1') = 1, 'archived row still exists');
select wtst.ok((wh_archive('location', (select id from wh_locations where code='A1-S1'), null, true) ->> 'is_active') = 'true', 'restored');
select wtst.fails($$delete from wh_items$$, 'permission denied', 'direct delete refused');
select wtst.fails($$insert into wh_items(barcode,name) values ('X','y')$$, 'permission denied', 'direct insert refused');
select wtst.fails($$update wh_items set name='z'$$, 'permission denied', 'direct update refused');
select wtst.ok((select count(*) from audit_log where table_name in ('wh_warehouses','wh_locations','wh_items')) > 0, 'changes are in the audit log');

-- viewer: reads, cannot write
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000002';
select wtst.ok((select count(*) from wh_warehouses) = 2, 'viewer can read warehouses');
select wtst.fails($$select wh_item_save(null, 'v', null, null, 'pcs', 0, 0, false, false, null, null)$$, 'PERMISSION_DENIED', 'viewer cannot write');
select wtst.fails($$select wh_archive('item', (select id from wh_items limit 1), 'x')$$, 'PERMISSION_DENIED', 'viewer cannot archive');
reset role;
select wtst.ok('wh_items' = any(backup_table_list()) and 'wh_warehouses' = any(backup_table_list()), 'new tables are in the backup list');
select 'WAREHOUSE_DB_TESTS_DONE';
