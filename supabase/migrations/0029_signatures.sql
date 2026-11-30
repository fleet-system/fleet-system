-- 0029: unified signatures for every request / approval path (owner request 2026/12/01).
--  * document_signatures: one row per signature (entity_type + entity_id + role). Append only: no update, no delete.
--    Replacing a signed role is allowed for is_admin() only; the old row stays (is_active = false).
--  * add_signature(): signer id, signer name and time are written by the server from auth.uid(); the browser cannot sign for someone else.
--    Each role needs the permission that role already needs today; no permission is added or changed.
--  * The audit row never stores the image.
-- No existing table, column or row changes. ASCII only. Safe to run more than once.
-- =====================================================================
create table if not exists document_signatures (
  id           uuid primary key default gen_random_uuid(),
  entity_type  text not null check (entity_type in ('maintenance_request','handover','renewal_plan','office_task','purchase_order','report','other')),
  entity_id    text not null,
  role         text not null check (length(role) between 2 and 40),
  image        text not null check (image like 'data:image/png;base64,%' and length(image) < 400000),
  signer_id    uuid not null,
  signer_name  text not null,
  signed_at    timestamptz not null default now(),
  is_active    boolean not null default true,
  replaced_by  uuid
);
create unique index if not exists document_signatures_active_uq on document_signatures(entity_type, entity_id, role) where is_active;
create index if not exists document_signatures_entity_idx on document_signatures(entity_type, entity_id);
alter table document_signatures enable row level security;
revoke all on document_signatures from anon, public;
revoke insert, update, delete, truncate, references, trigger on document_signatures from authenticated;
grant select on document_signatures to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'document_signatures' and policyname = 'p_select') then
    create policy p_select on document_signatures for select to authenticated using (has_perm('view'));
  end if;
end $$;

create or replace function signature_role_allowed(p_role text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when p_role in ('requester') then has_perm('create')
    when p_role in ('supervisor', 'approver', 'po_approver') then has_perm_text('approve_maintenance')
    when p_role in ('office_owner') then is_admin()
    else has_perm('edit')
  end
$$;

create or replace function add_signature(p_entity_type text, p_entity_id text, p_role text, p_image text)
returns document_signatures language plpgsql security definer set search_path = public as $$
declare r document_signatures; old_id uuid; nm text;
begin
  if auth.uid() is null then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if not (is_admin() or signature_role_allowed(p_role)) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select full_name into nm from profiles where user_id = auth.uid() and is_active;
  if nm is null then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select id into old_id from document_signatures where entity_type = p_entity_type and entity_id = p_entity_id and role = p_role and is_active;
  if old_id is not null and not is_admin() then raise exception 'SIGNATURE_LOCKED: this role is already signed'; end if;
  if old_id is not null then update document_signatures set is_active = false where id = old_id; end if;
  insert into document_signatures (entity_type, entity_id, role, image, signer_id, signer_name)
  values (p_entity_type, p_entity_id, p_role, p_image, auth.uid(), nm) returning * into r;
  if old_id is not null then update document_signatures set replaced_by = r.id where id = old_id; end if;
  insert into audit_log (table_name, record_id, action, changed_by, new_data)
  values ('document_signatures', r.id::text, 'INSERT', auth.uid(),
          jsonb_build_object('entity_type', p_entity_type, 'entity_id', p_entity_id, 'role', p_role, 'signer_name', nm, 'replaced', old_id is not null));
  return r;
end $$;

revoke execute on function signature_role_allowed(text) from public, anon;
revoke execute on function add_signature(text, text, text, text) from public, anon;
grant execute on function signature_role_allowed(text) to authenticated;
grant execute on function add_signature(text, text, text, text) to authenticated;

create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'cost_lines', 'office_tasks', 'office_reports', 'document_signatures', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;

select 'SIGNATURES_OK' as result;
