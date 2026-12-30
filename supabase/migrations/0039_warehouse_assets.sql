-- 0039: fixed assets and custody (owner request 2026/12/30): equipment, devices and tools, each with its own record, holder,
-- location and status. Optional link to a vehicle (vehicles.id) or an employee. Append only event history; signatures through
-- add_signature (entity other, id wh_asset_event:<event id>). Nothing is deleted (archive with a reason). ASCII only.
create sequence if not exists wh_asset_no_seq;
create table if not exists wh_assets (
  id           uuid primary key default gen_random_uuid(),
  asset_no     text not null unique default ('AS-' || lpad(nextval('wh_asset_no_seq')::text, 6, '0')),
  barcode      text not null unique default ('AS-' || lpad(currval('wh_asset_no_seq')::text, 6, '0')),
  name         text not null check (btrim(name) <> ''),
  category     text,
  serial_no    text,
  company_id   uuid references companies(id),
  site_id      uuid references sites(id),
  warehouse_id uuid references wh_warehouses(id),
  location_id  uuid references wh_locations(id),
  holder_employee_id uuid references employees(id),
  holder_name  text,
  vehicle_id   uuid references vehicles(id),
  status       text not null default 'in_stock' check (status in ('in_stock','assigned','maintenance','lost','retired')),
  purchase_date date,
  purchase_cost numeric(14,2) check (purchase_cost is null or purchase_cost >= 0),
  last_checked_at timestamptz,
  notes        text,
  is_active    boolean not null default true,
  archive_reason text,
  created_by   uuid default auth.uid(),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint wh_assets_barcode_chk check (barcode !~* '^wh-')
);
create table if not exists wh_asset_events (
  id         uuid primary key default gen_random_uuid(),
  asset_id   uuid not null references wh_assets(id),
  at         timestamptz not null default now(),
  event_type text not null check (event_type in ('register','handover','return','move','status','check','note')),
  holder_name text, holder_employee_id uuid, vehicle_id uuid, site_id uuid, location_id uuid,
  status     text,
  note       text,
  actor_id   uuid default auth.uid(),
  actor_name text
);
create index if not exists wh_assets_site_idx on wh_assets(site_id);
create index if not exists wh_assets_holder_idx on wh_assets(holder_employee_id);
create index if not exists wh_assets_vehicle_idx on wh_assets(vehicle_id);
create index if not exists wh_asset_events_asset_idx on wh_asset_events(asset_id, at);
do $$ begin
  if not exists (select 1 from pg_trigger where tgname = 'wh_asset_ev_immutable' and tgrelid = 'wh_asset_events'::regclass) then
    create trigger wh_asset_ev_immutable before update or delete on wh_asset_events for each row execute function _wh_immutable();
  end if;
end $$;
select _wh_secure_table('wh_assets');
select _wh_secure_table('wh_asset_events');

create or replace function _wh_asset_event(p_asset uuid, p_type text, p_note text) returns uuid language plpgsql security definer set search_path = public as $$
declare a wh_assets; e uuid;
begin
  select * into a from wh_assets where id = p_asset;
  insert into wh_asset_events (asset_id, event_type, holder_name, holder_employee_id, vehicle_id, site_id, location_id, status, note, actor_name)
  values (a.id, p_type, a.holder_name, a.holder_employee_id, a.vehicle_id, a.site_id, a.location_id, a.status, p_note, _wh_actor_name()) returning id into e;
  return e;
end $$;
revoke execute on function _wh_asset_event(uuid, text, text) from public, anon, authenticated;

create or replace function wh_asset_save(p_id uuid, p_name text, p_category text, p_serial text, p_company uuid, p_site uuid, p_warehouse uuid,
                                         p_location uuid, p_purchase_date date, p_cost numeric, p_notes text)
returns wh_assets language plpgsql security definer set search_path = public as $$
declare a wh_assets;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_site is not null and p_company is not null and not exists (select 1 from sites where id = p_site and company_id = p_company) then raise exception 'SITE_NOT_IN_COMPANY'; end if;
  if p_location is not null and not exists (select 1 from wh_locations where id = p_location and warehouse_id = p_warehouse) then raise exception 'LOCATION_NOT_IN_WAREHOUSE'; end if;
  if p_id is null then
    insert into wh_assets (name, category, serial_no, company_id, site_id, warehouse_id, location_id, purchase_date, purchase_cost, notes)
    values (btrim(p_name), nullif(trim(p_category), ''), nullif(trim(p_serial), ''), p_company, p_site, p_warehouse, p_location, p_purchase_date, p_cost, nullif(trim(p_notes), ''))
    returning * into a;
    perform _wh_asset_event(a.id, 'register', null);
  else
    update wh_assets set name = btrim(p_name), category = nullif(trim(p_category), ''), serial_no = nullif(trim(p_serial), ''), company_id = p_company,
           site_id = p_site, warehouse_id = p_warehouse, location_id = p_location, purchase_date = p_purchase_date, purchase_cost = p_cost,
           notes = nullif(trim(p_notes), ''), updated_at = now() where id = p_id returning * into a;
    if a.id is null then raise exception 'NOT_FOUND'; end if;
  end if;
  return a;
end $$;

-- returns the event id too, so the screen can ask for the receiver signature on it
create or replace function wh_asset_handover(p_id uuid, p_employee uuid, p_holder_name text, p_vehicle uuid, p_site uuid, p_note text)
returns wh_asset_events language plpgsql security definer set search_path = public as $$
declare a wh_assets; e uuid; ev wh_asset_events; nm text;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into a from wh_assets where id = p_id for update;
  if a.id is null or not a.is_active then raise exception 'NOT_FOUND'; end if;
  if a.status in ('lost','retired') then raise exception 'ASSET_NOT_AVAILABLE'; end if;
  if p_employee is not null then select full_name into nm from employees where id = p_employee; if nm is null then raise exception 'EMPLOYEE_NOT_FOUND'; end if; end if;
  nm := coalesce(nm, nullif(trim(p_holder_name), ''));
  if nm is null and p_vehicle is null then raise exception 'HOLDER_REQUIRED'; end if;
  update wh_assets set holder_employee_id = p_employee, holder_name = nm, vehicle_id = p_vehicle, site_id = coalesce(p_site, site_id),
         location_id = null, status = 'assigned', updated_at = now() where id = p_id;
  e := _wh_asset_event(p_id, 'handover', p_note);
  select * into ev from wh_asset_events where id = e;
  return ev;
end $$;

create or replace function wh_asset_return(p_id uuid, p_location uuid, p_note text)
returns wh_asset_events language plpgsql security definer set search_path = public as $$
declare a wh_assets; e uuid; ev wh_asset_events;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into a from wh_assets where id = p_id for update;
  if a.id is null or not a.is_active then raise exception 'NOT_FOUND'; end if;
  if a.status <> 'assigned' then raise exception 'NOT_ASSIGNED'; end if;
  if p_location is not null and not exists (select 1 from wh_locations where id = p_location and warehouse_id = a.warehouse_id) then raise exception 'LOCATION_NOT_IN_WAREHOUSE'; end if;
  update wh_assets set holder_employee_id = null, holder_name = null, vehicle_id = null, location_id = p_location, status = 'in_stock', updated_at = now() where id = p_id;
  e := _wh_asset_event(p_id, 'return', p_note);
  select * into ev from wh_asset_events where id = e;
  return ev;
end $$;

create or replace function wh_asset_move(p_id uuid, p_site uuid, p_warehouse uuid, p_location uuid, p_note text)
returns wh_assets language plpgsql security definer set search_path = public as $$
declare a wh_assets;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_location is not null and not exists (select 1 from wh_locations where id = p_location and warehouse_id = p_warehouse) then raise exception 'LOCATION_NOT_IN_WAREHOUSE'; end if;
  update wh_assets set site_id = p_site, warehouse_id = p_warehouse, location_id = p_location, updated_at = now() where id = p_id and is_active returning * into a;
  if a.id is null then raise exception 'NOT_FOUND'; end if;
  perform _wh_asset_event(p_id, 'move', p_note);
  return a;
end $$;

create or replace function wh_asset_status(p_id uuid, p_status text, p_note text)
returns wh_assets language plpgsql security definer set search_path = public as $$
declare a wh_assets;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_status not in ('in_stock','maintenance','lost','retired') then raise exception 'BAD_STATUS'; end if;
  if p_status in ('lost','retired') and coalesce(trim(p_note), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  update wh_assets set status = p_status, holder_employee_id = case when p_status = 'in_stock' then null else holder_employee_id end,
         holder_name = case when p_status = 'in_stock' then null else holder_name end, updated_at = now() where id = p_id and is_active returning * into a;
  if a.id is null then raise exception 'NOT_FOUND'; end if;
  perform _wh_asset_event(p_id, 'status', p_note);
  return a;
end $$;

create or replace function wh_asset_check(p_id uuid, p_note text default null)
returns wh_assets language plpgsql security definer set search_path = public as $$
declare a wh_assets;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  update wh_assets set last_checked_at = now() where id = p_id and is_active returning * into a;
  if a.id is null then raise exception 'NOT_FOUND'; end if;
  perform _wh_asset_event(p_id, 'check', p_note);
  return a;
end $$;

create or replace function wh_asset_archive(p_id uuid, p_reason text, p_restore boolean default false)
returns wh_assets language plpgsql security definer set search_path = public as $$
declare a wh_assets;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if not p_restore and coalesce(trim(p_reason), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  update wh_assets set is_active = p_restore, archive_reason = case when p_restore then null else trim(p_reason) end, updated_at = now() where id = p_id returning * into a;
  if a.id is null then raise exception 'NOT_FOUND'; end if;
  perform _wh_asset_event(p_id, 'note', case when p_restore then 'restored' else 'archived: ' || trim(p_reason) end);
  return a;
end $$;

create or replace view v_wh_asset_unsigned with (security_invoker = true) as
  select e.id as event_id, e.asset_id, a.asset_no, a.name, e.event_type, e.at, e.holder_name
    from wh_asset_events e join wh_assets a on a.id = e.asset_id
   where e.event_type in ('handover','return') and a.is_active
     and not exists (select 1 from document_signatures s where s.entity_type = 'other' and s.entity_id = 'wh_asset_event:' || e.id::text and s.is_active);
grant select on v_wh_asset_unsigned to authenticated;

do $$ declare f text; begin
  foreach f in array array['wh_asset_save(uuid,text,text,text,uuid,uuid,uuid,uuid,date,numeric,text)','wh_asset_handover(uuid,uuid,text,uuid,uuid,text)',
    'wh_asset_return(uuid,uuid,text)','wh_asset_move(uuid,uuid,uuid,uuid,text)','wh_asset_status(uuid,text,text)','wh_asset_check(uuid,text)',
    'wh_asset_archive(uuid,text,boolean)'] loop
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
               'wh_requests', 'wh_request_lines', 'wh_request_events', 'wh_counts', 'wh_count_lines', 'wh_assets', 'wh_asset_events', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;
select 'WAREHOUSE_ASSETS_OK' as result;
