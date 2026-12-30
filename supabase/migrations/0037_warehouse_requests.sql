-- 0037: warehouse issue requests (owner request 2026/12/30). Draft -> submitted -> approved/rejected -> issued -> received (or cancelled).
--  * Anyone with 'create' files a request; approval needs approve_maintenance (self approval only by admin).
--  * Issue = posted to the ledger through _wh_post (ref_type 'request'), only from non-excluded locations of the request's warehouse.
--  * Issue needs the keeper signature (entity other, id wh_issue:<request id>, role wh_issuer) and receipt the receiver signature (entity other, id wh_receipt:<request id>, role requester),
--    both through the existing add_signature(); signature_role_allowed is NOT changed.
--  * Every step is written to the append only wh_request_events. Nothing is deleted. ASCII only. Safe to run again.
create sequence if not exists wh_request_no_seq;
create table if not exists wh_requests (
  id           uuid primary key default gen_random_uuid(),
  request_no   text not null unique default ('RQ-' || lpad(nextval('wh_request_no_seq')::text, 6, '0')),
  warehouse_id uuid not null references wh_warehouses(id),
  site_id      uuid references sites(id),
  vehicle_id   uuid references vehicles(id),
  purpose      text,
  needed_date  date,
  status       text not null default 'draft' check (status in ('draft','submitted','approved','rejected','issued','received','cancelled')),
  requester_id uuid default auth.uid(),
  requester_name text,
  decided_by   uuid, decided_at timestamptz, decision_note text,
  issued_by    uuid, issued_at timestamptz,
  received_by  uuid, received_at timestamptz,
  cancel_reason text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create table if not exists wh_request_lines (
  id          uuid primary key default gen_random_uuid(),
  request_id  uuid not null references wh_requests(id),
  item_id     uuid not null references wh_items(id),
  qty_requested numeric(14,3) not null check (qty_requested > 0),
  qty_approved  numeric(14,3) check (qty_approved is null or qty_approved >= 0),
  qty_issued    numeric(14,3) not null default 0 check (qty_issued >= 0),
  unique (request_id, item_id)
);
create table if not exists wh_request_events (
  id         uuid primary key default gen_random_uuid(),
  request_id uuid not null references wh_requests(id),
  at         timestamptz not null default now(),
  actor_id   uuid default auth.uid(),
  actor_name text,
  action     text not null,
  note       text
);
create index if not exists wh_requests_status_idx on wh_requests(status, warehouse_id);
create index if not exists wh_request_lines_req_idx on wh_request_lines(request_id);
create index if not exists wh_request_events_req_idx on wh_request_events(request_id, at);
do $$ begin
  if not exists (select 1 from pg_trigger where tgname = 'wh_ev_immutable' and tgrelid = 'wh_request_events'::regclass) then
    create trigger wh_ev_immutable before update or delete on wh_request_events for each row execute function _wh_immutable();
  end if;
end $$;
select _wh_secure_table('wh_requests');
select _wh_secure_table('wh_request_lines');
select _wh_secure_table('wh_request_events');

create or replace function _wh_actor_name() returns text language sql stable security definer set search_path = public as $$
  select coalesce((select full_name from profiles where user_id = auth.uid() and is_active), 'unknown')
$$;
revoke execute on function _wh_actor_name() from public, anon, authenticated;

create or replace function _wh_req_event(p_req uuid, p_action text, p_note text) returns void language sql security definer set search_path = public as $$
  insert into wh_request_events (request_id, actor_name, action, note) values (p_req, _wh_actor_name(), p_action, p_note)
$$;
revoke execute on function _wh_req_event(uuid, text, text) from public, anon, authenticated;

-- create or edit a draft; p_lines = [{"item_id":"...","qty":2}]
create or replace function wh_request_save(p_id uuid, p_warehouse uuid, p_site uuid, p_vehicle uuid, p_purpose text, p_needed date, p_lines jsonb)
returns wh_requests language plpgsql security definer set search_path = public as $$
declare r wh_requests; l jsonb; n int := 0;
begin
  if not (is_admin() or has_perm('create')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if jsonb_typeof(coalesce(p_lines, '[]'::jsonb)) <> 'array' then raise exception 'BAD_LINES'; end if;
  if not exists (select 1 from wh_warehouses where id = p_warehouse and is_active) then raise exception 'WAREHOUSE_NOT_FOUND'; end if;
  if p_id is null then
    insert into wh_requests (warehouse_id, site_id, vehicle_id, purpose, needed_date, requester_name)
    values (p_warehouse, p_site, p_vehicle, nullif(trim(p_purpose), ''), p_needed, _wh_actor_name()) returning * into r;
    perform _wh_req_event(r.id, 'create', null);
  else
    select * into r from wh_requests where id = p_id for update;
    if r.id is null then raise exception 'NOT_FOUND'; end if;
    if r.status <> 'draft' then raise exception 'NOT_DRAFT'; end if;
    if r.requester_id is distinct from auth.uid() and not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
    update wh_requests set warehouse_id = p_warehouse, site_id = p_site, vehicle_id = p_vehicle, purpose = nullif(trim(p_purpose), ''),
           needed_date = p_needed, updated_at = now() where id = p_id returning * into r;
    delete from wh_request_lines where request_id = r.id;
  end if;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    if not exists (select 1 from wh_items where id = (l->>'item_id')::uuid and is_active) then raise exception 'ITEM_NOT_FOUND'; end if;
    insert into wh_request_lines (request_id, item_id, qty_requested) values (r.id, (l->>'item_id')::uuid, (l->>'qty')::numeric)
    on conflict (request_id, item_id) do update set qty_requested = wh_request_lines.qty_requested + excluded.qty_requested;
    n := n + 1;
  end loop;
  return r;
end $$;

create or replace function wh_request_submit(p_id uuid) returns wh_requests language plpgsql security definer set search_path = public as $$
declare r wh_requests;
begin
  select * into r from wh_requests where id = p_id for update;
  if r.id is null then raise exception 'NOT_FOUND'; end if;
  if r.requester_id is distinct from auth.uid() and not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if r.status <> 'draft' then raise exception 'NOT_DRAFT'; end if;
  if not exists (select 1 from wh_request_lines where request_id = p_id) then raise exception 'NO_LINES'; end if;
  update wh_requests set status = 'submitted', updated_at = now() where id = p_id returning * into r;
  perform _wh_req_event(p_id, 'submit', null);
  return r;
end $$;

-- p_lines optional: [{"line_id":"...","qty":1}] to approve less than requested
create or replace function wh_request_decide(p_id uuid, p_approve boolean, p_note text, p_lines jsonb default null)
returns wh_requests language plpgsql security definer set search_path = public as $$
declare r wh_requests; l jsonb;
begin
  if not (is_admin() or has_perm_text('approve_maintenance')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from wh_requests where id = p_id for update;
  if r.id is null then raise exception 'NOT_FOUND'; end if;
  if r.status <> 'submitted' then raise exception 'NOT_SUBMITTED'; end if;
  if r.requester_id = auth.uid() and not is_admin() then raise exception 'SELF_APPROVAL_NOT_ALLOWED'; end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  if p_approve then
    update wh_request_lines set qty_approved = qty_requested where request_id = p_id;
    if p_lines is not null then
      for l in select * from jsonb_array_elements(p_lines) loop
        update wh_request_lines set qty_approved = least((l->>'qty')::numeric, qty_requested)
         where id = (l->>'line_id')::uuid and request_id = p_id;
      end loop;
    end if;
    if not exists (select 1 from wh_request_lines where request_id = p_id and qty_approved > 0) then raise exception 'NOTHING_APPROVED'; end if;
  end if;
  update wh_requests set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(), decided_at = now(),
         decision_note = nullif(trim(p_note), ''), updated_at = now() where id = p_id returning * into r;
  perform _wh_req_event(p_id, case when p_approve then 'approve' else 'reject' end, p_note);
  return r;
end $$;

-- p_picks = [{"line_id":"...","location_id":"...","batch_id":null,"qty":1}]
create or replace function wh_request_issue(p_id uuid, p_picks jsonb)
returns wh_requests language plpgsql security definer set search_path = public as $$
declare r wh_requests; k jsonb; ln wh_request_lines; loc wh_locations; i int := 0; q numeric;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from wh_requests where id = p_id for update;
  if r.id is null then raise exception 'NOT_FOUND'; end if;
  if r.status <> 'approved' then raise exception 'NOT_APPROVED'; end if;
  if jsonb_typeof(coalesce(p_picks, '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p_picks, '[]'::jsonb)) = 0 then raise exception 'NO_PICKS'; end if;
  if not exists (select 1 from document_signatures where entity_type = 'other' and entity_id = 'wh_issue:' || p_id::text and role = 'wh_issuer' and is_active) then
    raise exception 'ISSUER_SIGNATURE_REQUIRED';
  end if;
  for k in select * from jsonb_array_elements(p_picks) loop
    i := i + 1; q := (k->>'qty')::numeric;
    select * into ln from wh_request_lines where id = (k->>'line_id')::uuid and request_id = p_id for update;
    if ln.id is null then raise exception 'BAD_LINE'; end if;
    select * into loc from wh_locations where id = (k->>'location_id')::uuid;
    if loc.id is null or loc.warehouse_id <> r.warehouse_id then raise exception 'LOCATION_NOT_IN_WAREHOUSE'; end if;
    if loc.exclude_from_available then raise exception 'LOCATION_NOT_AVAILABLE'; end if;
    if ln.qty_issued + q > coalesce(ln.qty_approved, 0) then raise exception 'OVER_APPROVED'; end if;
    perform _wh_post('issue', ln.item_id, nullif(k->>'batch_id', '')::uuid, loc.id, null, q, null, 'request ' || r.request_no, 'request', r.id,
                     r.vehicle_id, r.site_id, 'rq:' || r.id || ':' || i);
    update wh_request_lines set qty_issued = qty_issued + q where id = ln.id;
  end loop;
  if not exists (select 1 from wh_request_lines where request_id = p_id and qty_issued > 0) then raise exception 'NO_PICKS'; end if;
  update wh_requests set status = 'issued', issued_by = auth.uid(), issued_at = now(), updated_at = now() where id = p_id returning * into r;
  perform _wh_req_event(p_id, 'issue', null);
  return r;
end $$;

create or replace function wh_request_receive(p_id uuid, p_note text default null)
returns wh_requests language plpgsql security definer set search_path = public as $$
declare r wh_requests;
begin
  select * into r from wh_requests where id = p_id for update;
  if r.id is null then raise exception 'NOT_FOUND'; end if;
  if r.requester_id is distinct from auth.uid() and not (is_admin() or _wh_can_write()) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if r.status <> 'issued' then raise exception 'NOT_ISSUED'; end if;
  if not exists (select 1 from document_signatures where entity_type = 'other' and entity_id = 'wh_receipt:' || p_id::text and role = 'requester' and is_active) then
    raise exception 'RECEIVER_SIGNATURE_REQUIRED';
  end if;
  update wh_requests set status = 'received', received_by = auth.uid(), received_at = now(), updated_at = now() where id = p_id returning * into r;
  perform _wh_req_event(p_id, 'receive', p_note);
  return r;
end $$;

create or replace function wh_request_cancel(p_id uuid, p_reason text) returns wh_requests language plpgsql security definer set search_path = public as $$
declare r wh_requests;
begin
  select * into r from wh_requests where id = p_id for update;
  if r.id is null then raise exception 'NOT_FOUND'; end if;
  if r.requester_id is distinct from auth.uid() and not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if r.status not in ('draft','submitted','approved') then raise exception 'CANNOT_CANCEL'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  update wh_requests set status = 'cancelled', cancel_reason = trim(p_reason), updated_at = now() where id = p_id returning * into r;
  perform _wh_req_event(p_id, 'cancel', p_reason);
  return r;
end $$;

do $$ declare f text; begin
  foreach f in array array['wh_request_save(uuid,uuid,uuid,uuid,text,date,jsonb)','wh_request_submit(uuid)','wh_request_decide(uuid,boolean,text,jsonb)',
    'wh_request_issue(uuid,jsonb)','wh_request_receive(uuid,text)','wh_request_cancel(uuid,text)'] loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'cost_lines', 'office_tasks', 'office_reports', 'document_signatures', 'purchase_orders', 'custody_invoice_requests',
               'wh_warehouses', 'wh_locations', 'wh_categories', 'wh_items', 'wh_batches', 'wh_stock', 'wh_movements',
               'wh_requests', 'wh_request_lines', 'wh_request_events', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;
select 'WAREHOUSE_REQUESTS_OK' as result;
