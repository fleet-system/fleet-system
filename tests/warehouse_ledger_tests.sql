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
-- fixtures
select wh_warehouse_save(null,'L WH',(select id from companies order by name limit 1),null,null,null,null,null) where false;
set role authenticated;
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';
select wh_warehouse_save(null,'L WH',(select id from companies order by name limit 1),null,null,null,null,null);
select wh_location_save(null,(select id from wh_warehouses where name='L WH'),null,'S1','Sec','section',false,false,null,null);
select wh_location_save(null,(select id from wh_warehouses where name='L WH'),null,'S2','Sec2','section',false,false,null,null);
select wh_location_save(null,(select id from wh_warehouses where name='L WH'),null,'ST','Struct','section',true,false,null,null);
select wh_location_save(null,(select id from wh_warehouses where name='L WH'),null,'Q1','Quar','quarantine',false,true,null,null);
select wh_item_save(null,'Plain',null,null,'pcs',0,0,false,false,null,null);
select wh_item_save(null,'Batched',null,null,'kg',0,0,true,true,null,null);
insert into l select 's1',id from wh_locations where code='S1'; insert into l select 's2',id from wh_locations where code='S2';
insert into l select 'st',id from wh_locations where code='ST'; insert into l select 'q1',id from wh_locations where code='Q1';
insert into l select 'p',id from wh_items where name='Plain'; insert into l select 'b',id from wh_items where name='Batched';

select wtst.ok((select mv_type from wh_move('receipt',wtst.v('p'),null,null,wtst.v('s1'),10,2.5,null)) = 'receipt', 'receipt posted');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s1') and item_id=wtst.v('p')) = 10, 'stock = 10');
select wtst.fails($$select wh_move('issue',wtst.v('p'),null,wtst.v('s1'),null,11,null,null)$$,'INSUFFICIENT_STOCK','cannot issue more than in stock');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s1') and item_id=wtst.v('p')) = 10, 'refused issue changed nothing');
select wtst.ok((select count(*) from wh_movements) = 1, 'refused issue wrote no movement');
select wtst.ok((select mv_type from wh_move('issue',wtst.v('p'),null,wtst.v('s1'),null,4,null,'x')) = 'issue', 'issue 4');
select wtst.ok((select mv_type from wh_move('transfer',wtst.v('p'),null,wtst.v('s1'),wtst.v('s2'),3,null,null)) = 'transfer', 'transfer 3');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s1') and item_id=wtst.v('p')) = 3 and (select qty from wh_stock where location_id=wtst.v('s2') and item_id=wtst.v('p')) = 3, 'balances after transfer 3/3');
select wtst.fails($$select wh_move('transfer',wtst.v('p'),null,wtst.v('s1'),wtst.v('s1'),1,null,null)$$,'wh_mv_shape','transfer to same location refused');
select wtst.fails($$select wh_move('receipt',wtst.v('p'),null,null,wtst.v('st'),1,null,null)$$,'LOCATION_NOT_STORABLE','cannot store in structural location');
select wtst.fails($$select wh_move('receipt',wtst.v('p'),null,null,wtst.v('s1'),0,null,null)$$,'BAD_QTY','zero qty refused');
select wtst.fails($$select wh_move('receipt',wtst.v('b'),null,null,wtst.v('s1'),1,null,null)$$,'BATCH_REQUIRED','batch required for tracked item');
select wtst.fails($$select wh_move('adjust_in',wtst.v('p'),null,null,wtst.v('s1'),1,null,null)$$,'REASON_REQUIRED','adjustment needs a reason');
select wtst.ok((select id from wh_batch_save(wtst.v('b'),'B1',current_date+30)) is not null, 'batch created');
select wtst.fails($$select wh_batch_save(wtst.v('b'),'B1',current_date+99)$$,'EXPIRY_MISMATCH','same batch other expiry refused');
select wtst.ok((select mv_type from wh_move('receipt',wtst.v('b'),(select id from wh_batches where batch_code='B1'),null,wtst.v('s1'),5,null,null)) = 'receipt', 'batch receipt');
select wtst.fails($$select wh_move('issue',wtst.v('b'),null,wtst.v('s1'),null,1,null,null)$$,'BATCH_REQUIRED','issue without batch refused');
-- idempotency
select wh_move('receipt',wtst.v('p'),null,null,wtst.v('s1'),2,null,null,null,null,'K1');
select wh_move('receipt',wtst.v('p'),null,null,wtst.v('s1'),2,null,null,null,null,'K1');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s1') and item_id=wtst.v('p')) = 5, 'same idempotency key posts once (3+2)');
-- ledger immutable, even for admin function users
select wtst.fails($$update wh_movements set qty=99$$,'permission denied','direct update refused');
select wtst.fails($$delete from wh_movements$$,'permission denied','direct delete refused');
select wtst.fails($$insert into wh_stock(location_id,item_id,qty) values (wtst.v('s1'),wtst.v('p'),5)$$,'permission denied','direct stock write refused');
reset role;
select wtst.fails($$update wh_movements set qty=99$$,'LEDGER_IMMUTABLE','even superuser cannot update a movement');
select wtst.fails($$delete from wh_movements$$,'LEDGER_IMMUTABLE','even superuser cannot delete a movement');
select wtst.fails($$truncate wh_movements$$,'LEDGER_IMMUTABLE','even superuser cannot truncate');
select wtst.fails($$update wh_stock set qty=-1$$,'wh_stock_qty_check','negative stock refused by the database');
set role authenticated; set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';
-- reversal
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s2') and item_id=wtst.v('p')) = 3, 'before reversal s2=3');
select wtst.ok((select mv_type from wh_reverse((select id from wh_movements where mv_type='transfer'),'mistake')) = 'reversal', 'transfer reversed');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s1') and item_id=wtst.v('p')) = 8 and (select qty from wh_stock where location_id=wtst.v('s2') and item_id=wtst.v('p')) = 0, 'reversal moved qty back');
select wtst.fails($$select wh_reverse((select id from wh_movements where mv_type='transfer'),'again')$$,'ALREADY_REVERSED','second reversal refused');
select wtst.fails($$select wh_reverse((select id from wh_movements where mv_type='reversal'),'x')$$,'CANNOT_REVERSE','reversal of reversal refused');
select wtst.fails($$select wh_reverse((select id from wh_movements where mv_type='receipt' limit 1),'')$$,'REASON_REQUIRED','reversal needs a reason');
select wtst.ok((select count(*) from wh_verify()) = 0, 'wh_verify: stock equals ledger');
-- views
select wtst.ok((select total_qty from v_wh_item_totals where name='Plain') = 8, 'item total view');
select wh_move('receipt',wtst.v('p'),null,null,wtst.v('q1'),2,null,null);
select wtst.ok((select total_qty=10 and available_qty=8 from v_wh_item_totals where name='Plain'), 'excluded location not counted as available');
-- viewer
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000002';
select wtst.ok((select count(*) from v_wh_balance) > 0, 'viewer can read balances');
select wtst.fails($$select wh_move('receipt',wtst.v('p'),null,null,wtst.v('s1'),1,null,null)$$,'PERMISSION_DENIED','viewer cannot post');
select wtst.fails($$select wh_reverse((select id from wh_movements limit 1),'x')$$,'PERMISSION_DENIED','viewer cannot reverse');
select wtst.fails($$select _wh_post('receipt',wtst.v('p'),null,null,wtst.v('s1'),1,null,null,null,null,null,null,null)$$,'permission denied','_wh_post is not callable by the browser role');
reset role;
select wtst.ok('wh_stock' = any(backup_table_list()) and 'wh_movements' = any(backup_table_list()) and 'custody_invoice_requests' = any(backup_table_list()), 'ledger tables in backup list, custody kept');
select 'WAREHOUSE_LEDGER_TESTS_DONE';
