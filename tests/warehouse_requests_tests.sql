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
-- users: admin 01 (is_admin), viewer 02 ('view'); make 03 a requester with create, 04 an approver
insert into auth.users(id,email,raw_user_meta_data) values ('a0000000-0000-0000-0000-000000000003','req@test.local','{"full_name":"Req"}'),('a0000000-0000-0000-0000-000000000004','appr@test.local','{"full_name":"Appr"}') on conflict do nothing;
insert into profiles(user_id,full_name,is_active,is_admin) values ('a0000000-0000-0000-0000-000000000003','Req',true,false),('a0000000-0000-0000-0000-000000000004','Appr',true,false) on conflict (user_id) do nothing;
insert into user_permissions(user_id,permission) values ('a0000000-0000-0000-0000-000000000003','view'),('a0000000-0000-0000-0000-000000000003','create'),('a0000000-0000-0000-0000-000000000004','view'),('a0000000-0000-0000-0000-000000000004','create'),('a0000000-0000-0000-0000-000000000004','approve_maintenance'),('a0000000-0000-0000-0000-000000000004','edit') on conflict do nothing;
set role authenticated; set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';
select wh_warehouse_save(null,'R WH',(select id from companies order by name limit 1),null,null,null,null,null);
select wh_location_save(null,(select id from wh_warehouses where name='R WH'),null,'S1','Sec','section',false,false,null,null);
select wh_location_save(null,(select id from wh_warehouses where name='R WH'),null,'Q1','Quar','quarantine',false,true,null,null);
select wh_item_save(null,'Bolt',null,null,'pcs',0,0,false,false,null,null);
insert into l select 'wh',id from wh_warehouses where name='R WH'; insert into l select 's1',id from wh_locations where code='S1'; insert into l select 'q1',id from wh_locations where code='Q1'; insert into l select 'bolt',id from wh_items where name='Bolt';
select wh_move('receipt',wtst.v('bolt'),null,null,wtst.v('s1'),10,null,null);
select wh_move('receipt',wtst.v('bolt'),null,null,wtst.v('q1'),5,null,null);
-- requester files a request
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000003';
insert into l select 'rq', (select id from wh_request_save(null,wtst.v('wh'),null,null,'fix pump',null,jsonb_build_array(jsonb_build_object('item_id',wtst.v('bolt'),'qty',4))));
select wtst.ok((select status from wh_requests where id=wtst.v('rq'))='draft' and (select request_no from wh_requests where id=wtst.v('rq')) like 'RQ-%', 'draft request created with number');
select wtst.fails($$select wh_request_decide(wtst.v('rq'),true,null)$$,'PERMISSION_DENIED','requester cannot approve');
select wtst.fails($$select wh_request_decide(wtst.v('rq'),true,null)$$,'PERMISSION_DENIED','cannot approve a draft either');
select wtst.ok((select status from wh_request_submit(wtst.v('rq')))='submitted','submitted');
select wtst.fails($$select wh_request_save(wtst.v('rq'),wtst.v('wh'),null,null,'x',null,'[]')$$,'NOT_DRAFT','submitted request cannot be edited');
-- approver
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000004';
select wtst.fails($$select wh_request_decide(wtst.v('rq'),false,'')$$,'REASON_REQUIRED','rejection needs a reason');
select wtst.ok((select status from wh_request_decide(wtst.v('rq'),true,'ok'))='approved','approved');
select wtst.ok((select qty_approved from wh_request_lines where request_id=wtst.v('rq'))=4,'approved qty = requested');
select wtst.fails($$select wh_request_issue(wtst.v('rq'),jsonb_build_array(jsonb_build_object('line_id',(select id from wh_request_lines where request_id=wtst.v('rq')),'location_id',wtst.v('s1'),'qty',4)))$$,'ISSUER_SIGNATURE_REQUIRED','issue needs the keeper signature');
select add_signature('other','wh_issue:'||wtst.v('rq')::text,'wh_issuer','data:image/png;base64,AAAA');
select wtst.fails($$select wh_request_issue(wtst.v('rq'),jsonb_build_array(jsonb_build_object('line_id',(select id from wh_request_lines where request_id=wtst.v('rq')),'location_id',wtst.v('q1'),'qty',4)))$$,'LOCATION_NOT_AVAILABLE','cannot issue from excluded location');
select wtst.fails($$select wh_request_issue(wtst.v('rq'),jsonb_build_array(jsonb_build_object('line_id',(select id from wh_request_lines where request_id=wtst.v('rq')),'location_id',wtst.v('s1'),'qty',5)))$$,'OVER_APPROVED','cannot issue more than approved');
select wtst.ok((select status from wh_request_issue(wtst.v('rq'),jsonb_build_array(jsonb_build_object('line_id',(select id from wh_request_lines where request_id=wtst.v('rq')),'location_id',wtst.v('s1'),'qty',4))))='issued','issued');
select wtst.ok((select qty from wh_stock where location_id=wtst.v('s1') and item_id=wtst.v('bolt'))=6,'stock reduced by 4');
select wtst.ok((select count(*) from wh_movements where ref_type='request' and ref_id=wtst.v('rq'))=1,'ledger movement linked to the request');
select wtst.fails($$select wh_reverse((select id from wh_movements where ref_type='request' limit 1),'x')$$,'USE_DOCUMENT_REVERSAL','request movement cannot be reversed by hand');
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000003';
select wtst.fails($$select wh_request_receive(wtst.v('rq'))$$,'RECEIVER_SIGNATURE_REQUIRED','receipt needs the receiver signature');
select add_signature('other','wh_receipt:'||wtst.v('rq')::text,'requester','data:image/png;base64,AAAA');
select wtst.ok((select status from wh_request_receive(wtst.v('rq')))='received','received');
select wtst.ok((select count(*) from wh_request_events where request_id=wtst.v('rq'))=5,'five events logged (create, submit, approve, issue, receive)');
reset role;
select wtst.fails($$update wh_request_events set note='x'$$,'LEDGER_IMMUTABLE','events cannot be edited');
set role authenticated; set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000003';
-- self approval blocked for non admin approver; admin allowed
insert into l select 'rq2',(select id from wh_request_save(null,wtst.v('wh'),null,null,'self',null,jsonb_build_array(jsonb_build_object('item_id',wtst.v('bolt'),'qty',1))));
select wh_request_submit(wtst.v('rq2'));
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000004';
insert into l select 'rq3',(select id from wh_request_save(null,wtst.v('wh'),null,null,'mine',null,jsonb_build_array(jsonb_build_object('item_id',wtst.v('bolt'),'qty',1))));
select wh_request_submit(wtst.v('rq3'));
select wtst.fails($$select wh_request_decide(wtst.v('rq3'),true,null)$$,'SELF_APPROVAL_NOT_ALLOWED','approver cannot approve own request');
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000001';
select wtst.ok((select status from wh_request_decide(wtst.v('rq3'),true,null))='approved','admin may approve');
select wtst.ok((select status from wh_request_decide(wtst.v('rq2'),false,'no stock'))='rejected','rejected with reason');
select wtst.fails($$select wh_request_cancel(wtst.v('rq2'),'x')$$,'CANNOT_CANCEL','rejected request cannot be cancelled');
select wtst.ok((select status from wh_request_cancel(wtst.v('rq3'),'not needed'))='cancelled','approved request cancelled with reason');
-- viewer
set request.jwt.claim.sub = 'a0000000-0000-0000-0000-000000000002';
select wtst.fails($$select wh_request_save(null,wtst.v('wh'),null,null,'v',null,'[]')$$,'PERMISSION_DENIED','viewer cannot file a request');
select wtst.ok((select count(*) from wh_requests)=3,'viewer can read requests');
reset role;
select wtst.ok((select count(*) from wh_verify())=0,'ledger still equals stock');
select wtst.ok('wh_requests'=any(backup_table_list()) and 'wh_stock'=any(backup_table_list()),'request tables in backup list');
select 'WAREHOUSE_REQUESTS_TESTS_DONE';
