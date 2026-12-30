-- Warehouse ledger (0036): database rules. Fake data only. Run on fleet_ui after reset_ui_db.sh + 0033 applied.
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

create temp table l(k text primary key, v uuid); grant all on l to authenticated;
create or replace function wtst.v(x text) returns uuid language sql as $$ select v from l where k=x $$;
grant execute on function wtst.v(text) to authenticated;
insert into auth.users(id,email,raw_user_meta_data) values ('a0000000-0000-0000-0000-000000000004','appr@test.local','{"full_name":"Appr"}') on conflict do nothing;
insert into profiles(user_id,full_name,is_active,is_admin) values ('a0000000-0000-0000-0000-000000000004','Appr',true,false) on conflict (user_id) do nothing;
insert into user_permissions(user_id,permission) values ('a0000000-0000-0000-0000-000000000004','view'),('a0000000-0000-0000-0000-000000000004','approve_maintenance'),('a0000000-0000-0000-0000-000000000004','edit') on conflict do nothing;
set role authenticated; set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';
select wh_warehouse_save(null,'C WH',(select company_id from sites order by name limit 1),(select id from sites order by name limit 1),null,null,null,null);
select wh_location_save(null,(select id from wh_warehouses where name='C WH'),null,'S1','Sec','section',false,false,7,null);
select wh_location_save(null,(select id from wh_warehouses where name='C WH'),null,'S2','Sec2','section',false,false,null,null);
select wh_item_save(null,'Nut',null,null,'pcs',0,0,false,false,2,null);
select wh_item_save(null,'Pin',null,null,'pcs',0,0,false,false,null,null);
insert into l select 'wh',id from wh_warehouses where name='C WH'; insert into l select 's1',id from wh_locations where code='S1'; insert into l select 's2',id from wh_locations where code='S2';
insert into l select 'nut',id from wh_items where name='Nut'; insert into l select 'pin',id from wh_items where name='Pin';
select wh_move('receipt',wtst.v('nut'),null,null,wtst.v('s1'),10,null,null);
select wh_move('receipt',wtst.v('pin'),null,null,wtst.v('s1'),4,null,null);
select wtst.ok((select count(*) from v_wh_count_due where location_id=wtst.v('s1'))=1,'never counted location with a schedule is due');
select wtst.ok((select count(*) from v_wh_count_due where location_id=wtst.v('s2'))=0,'location without schedule is not due');
-- stocktake
insert into l select 'cn',(select id from wh_count_start(wtst.v('wh'),array[wtst.v('s1')],'monthly'));
select wtst.ok((select count(*) from wh_count_lines where count_id=wtst.v('cn'))=2,'two expected lines copied');
select wtst.fails($$select wh_count_start(wtst.v('wh'),array[wtst.v('s1')],null)$$,'COUNT_ALREADY_OPEN','same location cannot be counted twice at once');
select wtst.fails($$select wh_move('receipt',wtst.v('nut'),null,null,wtst.v('s1'),1,null,null)$$,'LOCATION_FROZEN','movements refused while counting');
select wtst.fails($$select wh_move('issue',wtst.v('nut'),null,wtst.v('s1'),null,1,null,null)$$,'LOCATION_FROZEN','issue refused while counting');
select wh_move('receipt',wtst.v('nut'),null,null,wtst.v('s2'),1,null,null);
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s2') and item_id=wtst.v('nut'))=1,'other locations keep working');
select wtst.fails($$select wh_count_finish(wtst.v('cn'))$$,'UNCOUNTED_LINES','cannot finish with uncounted lines');
select wh_count_line_set(wtst.v('cn'),wtst.v('s1'),wtst.v('nut'),null,8,'two missing');
select wh_count_line_set(wtst.v('cn'),wtst.v('s1'),wtst.v('pin'),null,4,null);
select wtst.fails($$select wh_count_line_set(wtst.v('cn'),wtst.v('s2'),wtst.v('nut'),null,1,null)$$,'LOCATION_NOT_IN_COUNT','line outside the counted locations refused');
select wtst.ok((select status from wh_count_finish(wtst.v('cn')))='review','finished -> review');
select wtst.fails($$select wh_count_line_set(wtst.v('cn'),wtst.v('s1'),wtst.v('nut'),null,9,null)$$,'COUNT_NOT_OPEN','no edits in review');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s1') and item_id=wtst.v('nut'))=10,'stock untouched before approval');
select wtst.ok((select status from wh_count_approve(wtst.v('cn'),'ok'))='approved','admin approves own count');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s1') and item_id=wtst.v('nut'))=8,'stock corrected to counted qty');
select wtst.ok((select count(*) from wh_movements where ref_type='count' and ref_id=wtst.v('cn'))=1,'one adjustment in the ledger (equal line posts nothing)');
select wtst.ok((select last_counted_at is not null from wh_locations where id=wtst.v('s1')),'last_counted_at set');
select wtst.ok((select count(*) from v_wh_count_due where location_id=wtst.v('s1'))=0,'no longer due');
select wtst.ok((select mv_type from wh_move('receipt',wtst.v('nut'),null,null,wtst.v('s1'),1,null,null))='receipt','location unfrozen after approval');
-- found an item that was not expected
insert into l select 'cn2',(select id from wh_count_start(wtst.v('wh'),array[wtst.v('s2')],null));
select wh_count_line_set(wtst.v('cn2'),wtst.v('s2'),wtst.v('nut'),null,1,null);
select wh_count_line_set(wtst.v('cn2'),wtst.v('s2'),wtst.v('pin'),null,3,'found');
select wh_count_finish(wtst.v('cn2'));
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000004';
select wtst.ok((select status from wh_count_approve(wtst.v('cn2')))='approved','approver (not the starter) approves');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s2') and item_id=wtst.v('pin'))=3,'found item added by adjustment');
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';
select wtst.ok((select status from wh_count_cancel((select id from wh_count_start(wtst.v('wh'),array[wtst.v('s2')],null)),'test'))='cancelled','cancelled with reason');
select wtst.ok((select count(*) from wh_verify())=0,'ledger equals stock after counts');
-- assets
insert into l select 'as',(select id from wh_asset_save(null,'Pump 1','pump','SN1',(select company_id from sites order by name limit 1),(select id from sites order by name limit 1),wtst.v('wh'),wtst.v('s1'),null,1500,null));
select wtst.ok((select asset_no='AS-000001' and barcode='AS-000001' from wh_assets where id=wtst.v('as')),'asset number and barcode');
select wtst.fails($$select wh_asset_save(null,'Bad',null,null,(select id from companies order by name limit 1),(select id from sites where company_id<>(select id from companies order by name limit 1) limit 1),null,null,null,null,null)$$,'SITE_NOT_IN_COMPANY','site must belong to company');
insert into l select 'emp',id from employees limit 1;
insert into l select 'ev',(select id from wh_asset_handover(wtst.v('as'),null,'Ali',null,null,'for the field'));
select wtst.ok((select status='assigned' and holder_name='Ali' and location_id is null from wh_assets where id=wtst.v('as')),'handover sets holder, clears location');
select wtst.ok((select count(*) from v_wh_asset_unsigned where event_id=wtst.v('ev'))=1,'unsigned handover is listed');
select add_signature('other','wh_asset_event:'||wtst.v('ev')::text,'requester','data:image/png;base64,AAAA');
select wtst.ok((select count(*) from v_wh_asset_unsigned where event_id=wtst.v('ev'))=0,'signed handover leaves the unsigned list');
select wtst.fails($$select wh_asset_handover(wtst.v('as'),null,null,null,null,null)$$,'HOLDER_REQUIRED','handover needs a holder');
select wtst.fails($$select wh_asset_status(wtst.v('as'),'lost',null)$$,'REASON_REQUIRED','lost needs a reason');
select wh_asset_return(wtst.v('as'),wtst.v('s2'),null);
select wtst.ok((select status='in_stock' and location_id=wtst.v('s2') and holder_name is null from wh_assets where id=wtst.v('as')),'returned to a location');
select wtst.fails($$select wh_asset_return(wtst.v('as'),null,null)$$,'NOT_ASSIGNED','cannot return what is not assigned');
select wtst.ok((select last_checked_at from wh_asset_check(wtst.v('as'),'seen')) is not null,'asset checked');
select wtst.ok((select count(*) from wh_asset_events where asset_id=wtst.v('as'))=4,'events: register, handover, return, check');
reset role;
select wtst.fails($$update wh_asset_events set note='x'$$,'LEDGER_IMMUTABLE','asset history cannot be edited');
select wtst.ok('wh_assets'=any(backup_table_list()) and 'wh_count_lines'=any(backup_table_list()),'tables in backup list');
select wtst.ok((select vehicles_total from v_farm_summary where site_name=(select name from sites order by name limit 1))>=0,'farm summary readable');
select 'WAREHOUSE_COUNTS_ASSETS_TESTS_DONE';
