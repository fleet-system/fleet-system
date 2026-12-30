-- 0032: personal_custody (عهدة شخصية). Table already exists in production (created 2026/12/30); this file only records it
-- so the schema can be rebuilt. Idempotent. Read-only for the app (rows come from the Excel sheet, key = sheet + row).
create table if not exists personal_custody (
  id uuid primary key default gen_random_uuid(),
  source_sheet text not null default 'عهدة_شخصية',
  source_row int not null,
  seq_no int, custody_no int, entry_date date, holder text, project text, plate_text text,
  vehicle_id uuid, description text, movement_type text, amount numeric not null default 0,
  doc_no text, registered text, notes text, balance_after numeric,
  is_active boolean not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (source_sheet, source_row)
);
alter table personal_custody enable row level security;
revoke all on personal_custody from anon, public;
revoke insert, update, delete, truncate, references, trigger on personal_custody from authenticated;
grant select on personal_custody to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'personal_custody' and policyname = 'p_select') then
    create policy p_select on personal_custody for select to authenticated using (has_perm('view'));
  end if;
end $$;
