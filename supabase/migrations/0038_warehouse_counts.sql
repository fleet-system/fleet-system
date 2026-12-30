-- 0038: warehouse stocktake (owner request 2026/12/30). Start (locations are frozen, expected qty copied) -> count lines -> review -> approve.
--  * Approval writes the differences to the ledger as adjust_in / adjust_out (ref_type 'count'), never edits stock directly.
--  * Counter and approver differ unless admin. Cancel keeps the record. ASCII only. Safe to run again.
create sequence if not exists wh_count_no_seq;
create table if not exists wh_counts (
  id           uuid primary key default gen_random_uuid(),
  count_no     text not null unique default ('CN-' || lpad(nextval('wh_count_no_seq')::text, 6, '0')),
  warehouse_id uuid not null references wh_warehouses(id),
  location_ids uuid[] not null check (cardinality(location_ids) > 0),
  status       text not null default 'open' check (status in ('open','review','approved','cancelled')),
  notes        text,
  started_by   uuid default auth.uid(), started_at timestamptz not null default now(),
  finished_at  timestamptz,
  approved_by  uuid, approved_at timestamptz, approval_note text,
  cancel_reason text
);
create table if not exists wh_count_lines (
  id          uuid primary key default gen_random_uuid(),
  count_id    uuid not null references wh_counts(id),
  location_id uuid not null references wh_locations(id),
  item_id     uuid not null references wh_items(id),
  batch_id    uuid references wh_batches(id),
  batch_key   uuid generated always as (coalesce(batch_id, '00000000-0000-0000-0000-000000000000'::uuid)) stored,
  expected_qty numeric(14,3) not null check (expected_qty >= 0),
  counted_qty  numeric(14,3) check (counted_qty is null or counted_qty >= 0),
  counted_by   uuid, counted_at timestamptz, note text,
  unique (count_id, location_id, item_id, batch_key)
);
create index if not exists wh_count_lines_count_idx on wh_count_lines(count_id);
select _wh_secure_table('wh_counts');
select _wh_secure_table('wh_count_lines');

create or replace function wh_count_start(p_warehouse uuid, p_locations uuid[], p_notes text default null)
returns wh_counts language plpgsql security definer set search_path = public as $$
declare c wh_counts; n int;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_locations is null or cardinality(p_locations) = 0 then raise exception 'NO_LOCATIONS'; end if;
  select count(*) into n from wh_locations where id = any(p_locations) and warehouse_id = p_warehouse and is_active;
  if n <> cardinality(p_locations) then raise exception 'LOCATION_NOT_IN_WAREHOUSE'; end if;
  if exists (select 1 from wh_counts where status in ('open','review') and location_ids && p_locations) then raise exception 'COUNT_ALREADY_OPEN'; end if;
  insert into wh_counts (warehouse_id, location_ids, notes) values (p_warehouse, p_locations, nullif(trim(p_notes), '')) returning * into c;
  insert into wh_count_lines (count_id, location_id, item_id, batch_id, expected_qty)
    select c.id, s.location_id, s.item_id, s.batch_id, s.qty from wh_stock s where s.location_id = any(p_locations) and s.qty > 0;
  return c;
end $$;

-- counted_qty for one place; a place not in stock (found extra) is added with expected 0
create or replace function wh_count_line_set(p_count uuid, p_location uuid, p_item uuid, p_batch uuid, p_qty numeric, p_note text default null)
returns wh_count_lines language plpgsql security definer set search_path = public as $$
declare c wh_counts; l wh_count_lines;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into c from wh_counts where id = p_count for update;
  if c.id is null then raise exception 'NOT_FOUND'; end if;
  if c.status <> 'open' then raise exception 'COUNT_NOT_OPEN'; end if;
  if not (p_location = any(c.location_ids)) then raise exception 'LOCATION_NOT_IN_COUNT'; end if;
  if p_qty is null or p_qty < 0 then raise exception 'BAD_QTY'; end if;
  insert into wh_count_lines (count_id, location_id, item_id, batch_id, expected_qty, counted_qty, counted_by, counted_at, note)
  values (p_count, p_location, p_item, p_batch, 0, p_qty, auth.uid(), now(), nullif(trim(p_note), ''))
  on conflict (count_id, location_id, item_id, batch_key) do update
    set counted_qty = excluded.counted_qty, counted_by = auth.uid(), counted_at = now(), note = coalesce(excluded.note, wh_count_lines.note)
  returning * into l;
  return l;
end $$;

create or replace function wh_count_finish(p_id uuid) returns wh_counts language plpgsql security definer set search_path = public as $$
declare c wh_counts;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into c from wh_counts where id = p_id for update;
  if c.id is null then raise exception 'NOT_FOUND'; end if;
  if c.status <> 'open' then raise exception 'COUNT_NOT_OPEN'; end if;
  if exists (select 1 from wh_count_lines where count_id = p_id and counted_qty is null) then raise exception 'UNCOUNTED_LINES'; end if;
  update wh_counts set status = 'review', finished_at = now() where id = p_id returning * into c;
  return c;
end $$;

create or replace function wh_count_approve(p_id uuid, p_note text default null)
returns wh_counts language plpgsql security definer set search_path = public as $$
declare c wh_counts; l record; d numeric;
begin
  if not (is_admin() or has_perm_text('approve_maintenance')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into c from wh_counts where id = p_id for update;
  if c.id is null then raise exception 'NOT_FOUND'; end if;
  if c.status <> 'review' then raise exception 'COUNT_NOT_IN_REVIEW'; end if;
  if c.started_by = auth.uid() and not is_admin() then raise exception 'SELF_APPROVAL_NOT_ALLOWED'; end if;
  for l in select * from wh_count_lines where count_id = p_id loop
    d := l.counted_qty - l.expected_qty;
    if d > 0 then
      perform _wh_post('adjust_in', l.item_id, l.batch_id, null, l.location_id, d, null, 'stocktake ' || c.count_no, 'count', c.id, null, null, 'cn:' || l.id, c.id);
    elsif d < 0 then
      perform _wh_post('adjust_out', l.item_id, l.batch_id, l.location_id, null, -d, null, 'stocktake ' || c.count_no, 'count', c.id, null, null, 'cn:' || l.id, c.id);
    end if;
  end loop;
  update wh_locations set last_counted_at = now() where id = any(c.location_ids);
  update wh_counts set status = 'approved', approved_by = auth.uid(), approved_at = now(), approval_note = nullif(trim(p_note), '') where id = p_id returning * into c;
  return c;
end $$;

create or replace function wh_count_cancel(p_id uuid, p_reason text) returns wh_counts language plpgsql security definer set search_path = public as $$
declare c wh_counts;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  select * into c from wh_counts where id = p_id for update;
  if c.id is null then raise exception 'NOT_FOUND'; end if;
  if c.status not in ('open','review') then raise exception 'CANNOT_CANCEL'; end if;
  update wh_counts set status = 'cancelled', cancel_reason = trim(p_reason) where id = p_id returning * into c;
  return c;
end $$;

create or replace view v_wh_count_due with (security_invoker = true) as
  select l.id as location_id, l.warehouse_id, l.code, l.name, l.count_every_days, l.last_counted_at,
         case when l.last_counted_at is null then null else (current_date - l.last_counted_at::date) end as days_since
    from wh_locations l
   where l.is_active and l.count_every_days is not null and not l.is_structural
     and (l.last_counted_at is null or l.last_counted_at < now() - (l.count_every_days || ' days')::interval);
grant select on v_wh_count_due to authenticated;

do $$ declare f text; begin
  foreach f in array array['wh_count_start(uuid,uuid[],text)','wh_count_line_set(uuid,uuid,uuid,uuid,numeric,text)','wh_count_finish(uuid)',
    'wh_count_approve(uuid,text)','wh_count_cancel(uuid,text)'] loop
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
               'wh_requests', 'wh_request_lines', 'wh_request_events', 'wh_counts', 'wh_count_lines', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;
select 'WAREHOUSE_COUNTS_OK' as result;
