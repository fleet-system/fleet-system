-- =====================================================================
-- نظام إدارة الأسطول والمواقع الزراعية
-- المرحلة الأولى — الملف 1: الجداول والعلاقات الأساسية
-- قاعدة البيانات: PostgreSQL (Supabase)
-- ملاحظات عامة:
--   * التواريخ تُخزَّن كنوع date (معياري YYYY-MM-DD) ويُرفض التاريخ غير الصحيح تلقائياً (مثل 2026-02-31).
--   * الأوقات تُخزَّن timestamptz وتُعرض بتوقيت Asia/Riyadh.
--   * المبالغ numeric(12,2) بالريال السعودي.
--   * لا يُحذف أي سجل تشغيلي حذفاً فعلياً؛ يُؤرشف عبر deleted_at.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- الأنواع (Enums)
-- ---------------------------------------------------------------------
create type site_kind            as enum ('farm', 'nursery', 'other');
create type employee_status      as enum ('active', 'on_leave', 'terminated', 'other');
create type vehicle_op_status    as enum ('working', 'stopped', 'under_maintenance', 'accident_damaged');
create type vehicle_location     as enum ('inside_site', 'outside_site', 'in_workshop');
create type doc_type             as enum ('iqama', 'driving_license', 'registration', 'periodic_inspection');
create type payment_status       as enum ('unpaid', 'partially_paid', 'paid');
create type accident_status      as enum ('new', 'awaiting_estimate', 'awaiting_repair', 'repairing', 'completed');
create type handover_kind        as enum ('receive', 'deliver');
create type handover_state       as enum ('draft', 'approved', 'cancelled');
create type maint_item_kind      as enum ('part', 'labor', 'other');
create type odometer_source      as enum ('manual', 'oil_change', 'maintenance', 'accident', 'handover', 'import', 'correction');
create type app_permission       as enum (
  'view',            -- عرض البيانات
  'create',          -- إضافة السجلات
  'edit',            -- تعديل السجلات
  'invoices',        -- إدارة الفواتير والاطلاع على صورها
  'view_sensitive',  -- الاطلاع على أرقام الإقامات والجوالات وصور الوثائق الشخصية
  'export',          -- تصدير Excel
  'import',          -- استيراد Excel
  'manage_users',    -- إدارة المستخدمين
  'settings'         -- تعديل الإعدادات والشركات والمواقع
);

-- ---------------------------------------------------------------------
-- الإعدادات
-- ---------------------------------------------------------------------
create table app_settings (
  key         text primary key,
  value       jsonb not null,
  description text,
  updated_at  timestamptz not null default now(),
  updated_by  uuid
);

-- ---------------------------------------------------------------------
-- المستخدمون والصلاحيات (مرتبطة بـ auth.users في Supabase)
-- ---------------------------------------------------------------------
create table profiles (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  full_name   text not null default '',
  email       text,
  is_admin    boolean not null default false,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table user_permissions (
  user_id     uuid not null references profiles(user_id) on delete cascade,
  permission  app_permission not null,
  granted_at  timestamptz not null default now(),
  granted_by  uuid,
  primary key (user_id, permission)
);

-- ---------------------------------------------------------------------
-- الشركات والمواقع
-- ---------------------------------------------------------------------
create table companies (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  is_active   boolean not null default true,
  notes       text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint companies_name_unique unique (name)
);

create table sites (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references companies(id),   -- الشركة التي يتبع لها الموقع
  name        text not null,
  kind        site_kind not null default 'farm',
  is_active   boolean not null default true,
  notes       text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint sites_name_unique unique (name)
);

-- سجل تغيّر تبعية الموقع للشركة أو اسمه (للحفاظ على التاريخ)
create table site_history (
  id          bigint generated always as identity primary key,
  site_id     uuid not null references sites(id),
  field       text not null,
  old_value   text,
  new_value   text,
  changed_at  timestamptz not null default now(),
  changed_by  uuid
);

-- ---------------------------------------------------------------------
-- الموظفون
-- ---------------------------------------------------------------------
create sequence employee_code_seq;

create table employees (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique default ('EMP-' || lpad(nextval('employee_code_seq')::text, 4, '0')),
  full_name   text not null,
  company_id  uuid references companies(id),
  site_id     uuid references sites(id),
  job_title   text,
  status      employee_status not null default 'active',
  notes       text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

-- البيانات الحساسة في جدول منفصل حتى لا يراها إلا المخوّل (view_sensitive)
create table employee_private (
  employee_id        uuid primary key references employees(id),
  iqama_no           text,
  mobile             text,
  driving_license_no text,
  updated_at         timestamptz not null default now(),
  constraint iqama_digits  check (iqama_no  is null or iqama_no  ~ '^[0-9]{10}$'),
  constraint mobile_format check (mobile    is null or mobile    ~ '^\+?[0-9]{9,15}$')
);
create unique index employee_private_iqama_unique on employee_private(iqama_no) where iqama_no is not null;

-- ---------------------------------------------------------------------
-- السيارات
-- ---------------------------------------------------------------------
create sequence vehicle_code_seq;

create table vehicles (
  id                   uuid primary key default gen_random_uuid(),
  code                 text not null unique default ('VEH-' || lpad(nextval('vehicle_code_seq')::text, 4, '0')),
  plate_no             text not null,
  make                 text,                         -- الماركة
  vehicle_type         text,                         -- نوع السيارة (بيك أب، ونيت، باص...)
  model                text,                         -- الموديل
  manufacture_year     int check (manufacture_year between 1950 and 2100),
  color                text,
  vin                  text,                         -- رقم الهيكل
  engine_no            text,
  owner_company_id     uuid not null references companies(id),  -- الشركة المالكة (مستقلة عن الموقع)
  site_id              uuid references sites(id),               -- الموقع الذي تعمل فيه حالياً
  current_driver_id    uuid references employees(id),           -- السائق المسؤول حالياً
  odometer             int not null default 0 check (odometer >= 0),
  odometer_updated_at  timestamptz,
  location_status      vehicle_location not null default 'inside_site',
  op_status            vehicle_op_status not null default 'working',
  site_entry_date      date,
  oil_interval_km      int not null default 10000 check (oil_interval_km between 500 and 100000),
  notes                text,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  deleted_at           timestamptz
);
create unique index vehicles_plate_active_unique on vehicles(plate_no) where deleted_at is null;
create unique index vehicles_vin_unique on vehicles(vin) where vin is not null and deleted_at is null;

-- سجل تاريخي لكل تغيّر في السائق/الموقع/الشركة المالكة/الحالة/اللوحة
create table vehicle_field_history (
  id          bigint generated always as identity primary key,
  vehicle_id  uuid not null references vehicles(id),
  field       text not null,
  old_value   text,
  new_value   text,
  old_label   text,
  new_label   text,
  changed_at  timestamptz not null default now(),
  changed_by  uuid
);
create index on vehicle_field_history(vehicle_id, changed_at desc);

-- فترات مسؤولية الموظفين عن السيارات
create table vehicle_assignments (
  id           uuid primary key default gen_random_uuid(),
  vehicle_id   uuid not null references vehicles(id),
  employee_id  uuid not null references employees(id),
  start_at     timestamptz not null default now(),
  end_at       timestamptz,
  handover_id  uuid,   -- يُربط بنموذج التسليم (FK أدناه)
  notes        text,
  constraint assignment_period check (end_at is null or end_at >= start_at)
);
create unique index one_open_assignment_per_vehicle on vehicle_assignments(vehicle_id) where end_at is null;
create index on vehicle_assignments(employee_id);

-- قراءات العداد الموثقة
create table odometer_readings (
  id          bigint generated always as identity primary key,
  vehicle_id  uuid not null references vehicles(id),
  reading     int not null check (reading >= 0),
  read_at     timestamptz not null default now(),
  source      odometer_source not null default 'manual',
  reason      text,
  created_by  uuid
);
create index on odometer_readings(vehicle_id, read_at desc);

-- ---------------------------------------------------------------------
-- التفويضات
-- ---------------------------------------------------------------------
create table authorizations (
  id             uuid primary key default gen_random_uuid(),
  vehicle_id     uuid not null references vehicles(id),
  employee_id    uuid not null references employees(id),
  is_authorized  boolean not null default true,
  auth_no        text,
  issue_date     date,
  expiry_date    date,
  notes          text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz,
  constraint auth_dates check (issue_date is null or expiry_date is null or expiry_date >= issue_date)
);
create index on authorizations(vehicle_id, employee_id);

-- ---------------------------------------------------------------------
-- الوثائق (الإقامة، الرخصة، الاستمارة، الفحص الدوري)
-- التفويض له جدوله الخاص ويظهر ضمن عرض الوثائق الموحّد.
-- ---------------------------------------------------------------------
create table documents (
  id           uuid primary key default gen_random_uuid(),
  doc_type     doc_type not null,
  employee_id  uuid references employees(id),
  vehicle_id   uuid references vehicles(id),
  doc_no       text,
  issue_date   date,
  expiry_date  date,
  notes        text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz,
  constraint doc_owner check (
    (doc_type in ('iqama','driving_license')              and employee_id is not null and vehicle_id is null) or
    (doc_type in ('registration','periodic_inspection')   and vehicle_id  is not null and employee_id is null)
  ),
  constraint doc_dates check (issue_date is null or expiry_date is null or expiry_date >= issue_date)
);
create index on documents(employee_id);
create index on documents(vehicle_id);
create index on documents(expiry_date);

-- ---------------------------------------------------------------------
-- تغيير الزيت
-- ---------------------------------------------------------------------
create sequence oil_no_seq;

create table oil_changes (
  id                 uuid primary key default gen_random_uuid(),
  oil_no             text not null unique default ('OIL-' || lpad(nextval('oil_no_seq')::text, 6, '0')),
  vehicle_id         uuid not null references vehicles(id),
  site_id            uuid references sites(id),        -- لقطة: موقع السيارة وقت العملية
  owner_company_id   uuid references companies(id),    -- لقطة: الشركة المالكة وقت العملية
  payer_company_id   uuid references companies(id),    -- الجهة التي دفعت الفاتورة
  change_date        date not null,
  odometer           int not null check (odometer >= 0),
  interval_km        int not null check (interval_km between 500 and 100000),
  next_odometer      int generated always as (odometer + interval_km) stored,
  workshop           text,
  oil_type           text,
  filter_type        text,
  oil_cost           numeric(12,2) not null default 0 check (oil_cost >= 0),
  filter_cost        numeric(12,2) not null default 0 check (filter_cost >= 0),
  extra_cost         numeric(12,2) not null default 0 check (extra_cost >= 0),
  total              numeric(12,2) generated always as (oil_cost + filter_cost + extra_cost) stored,
  invoice_no         text,
  payment_status     payment_status not null default 'paid',
  notes              text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  created_by         uuid,
  deleted_at         timestamptz
);
create index on oil_changes(vehicle_id, change_date desc, odometer desc);

-- ---------------------------------------------------------------------
-- الصيانة الدورية والإصلاحات (رأس + بنود)
-- ---------------------------------------------------------------------
create sequence maint_no_seq;

create table maintenance (
  id                 uuid primary key default gen_random_uuid(),
  maint_no           text not null unique default ('MNT-' || lpad(nextval('maint_no_seq')::text, 6, '0')),
  vehicle_id         uuid not null references vehicles(id),
  site_id            uuid references sites(id),
  owner_company_id   uuid references companies(id),
  payer_company_id   uuid references companies(id),
  maint_date         date not null,
  odometer           int check (odometer >= 0),
  maint_type         text not null,                 -- دورية، إصلاح، كهرباء، إطارات...
  fault_description  text,
  workshop           text,
  parts_cost         numeric(12,2) not null default 0,   -- يُحسب تلقائياً من البنود
  labor_cost         numeric(12,2) not null default 0,   -- يُحسب تلقائياً من البنود
  other_cost         numeric(12,2) not null default 0,   -- يُحسب تلقائياً من البنود
  subtotal           numeric(12,2) generated always as (parts_cost + labor_cost + other_cost) stored,
  vat_amount         numeric(12,2) not null default 0 check (vat_amount >= 0),
  total              numeric(12,2) generated always as (parts_cost + labor_cost + other_cost + vat_amount) stored,
  invoice_no         text,
  payment_status     payment_status not null default 'unpaid',
  status_before      vehicle_op_status,
  status_after       vehicle_op_status,
  notes              text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  created_by         uuid,
  deleted_at         timestamptz
);
create index on maintenance(vehicle_id, maint_date desc);

create table maintenance_items (
  id              uuid primary key default gen_random_uuid(),
  maintenance_id  uuid not null references maintenance(id),
  kind            maint_item_kind not null default 'part',
  description     text not null,
  quantity        numeric(10,2) not null default 1 check (quantity > 0),
  unit_price      numeric(12,2) not null default 0 check (unit_price >= 0),
  line_total      numeric(12,2) generated always as (round(quantity * unit_price, 2)) stored,
  sort_order      int not null default 0,
  deleted_at      timestamptz
);
create index on maintenance_items(maintenance_id);

-- ---------------------------------------------------------------------
-- الحوادث
-- ---------------------------------------------------------------------
create sequence accident_no_seq;

create table accidents (
  id                 uuid primary key default gen_random_uuid(),
  accident_no        text not null unique default ('ACC-' || lpad(nextval('accident_no_seq')::text, 6, '0')),
  vehicle_id         uuid not null references vehicles(id),
  driver_id          uuid references employees(id),
  site_id            uuid references sites(id),
  owner_company_id   uuid references companies(id),
  payer_company_id   uuid references companies(id),
  occurred_at        timestamptz not null,
  odometer           int check (odometer >= 0),
  description        text,
  damages            text,
  workshop           text,
  parts_cost         numeric(12,2) not null default 0 check (parts_cost >= 0),
  labor_cost         numeric(12,2) not null default 0 check (labor_cost >= 0),
  extra_cost         numeric(12,2) not null default 0 check (extra_cost >= 0),
  total              numeric(12,2) generated always as (parts_cost + labor_cost + extra_cost) stored,
  status             accident_status not null default 'new',
  repair_start_date  date,
  repair_end_date    date,
  back_to_work_date  date,
  payment_status     payment_status not null default 'unpaid',
  notes              text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  created_by         uuid,
  deleted_at         timestamptz,
  constraint accident_repair_dates check (repair_end_date is null or repair_start_date is null or repair_end_date >= repair_start_date)
);
create index on accidents(vehicle_id, occurred_at desc);

-- ---------------------------------------------------------------------
-- نماذج الاستلام والتسليم
-- ---------------------------------------------------------------------
create sequence handover_no_seq;

create table handovers (
  id                   uuid primary key default gen_random_uuid(),
  form_no              text not null unique default ('HO-' || lpad(nextval('handover_no_seq')::text, 6, '0')),
  kind                 handover_kind not null,
  company_id           uuid references companies(id),
  site_id              uuid references sites(id),
  vehicle_id           uuid not null references vehicles(id),
  from_employee_id     uuid references employees(id),   -- المسلِّم
  to_employee_id       uuid references employees(id),   -- المستلِم
  occurred_at          timestamptz not null default now(),
  odometer             int check (odometer >= 0),
  fuel_level           text check (fuel_level in ('empty','quarter','half','three_quarters','full')),
  body_condition       text,
  tires_condition      text,
  lights_condition     text,
  ac_condition         text,
  tools_equipment      text,
  prior_damages        text,
  notes                text,
  from_signature_path  text,   -- مسار صورة التوقيع في التخزين
  to_signature_path    text,
  state                handover_state not null default 'draft',
  approved_at          timestamptz,
  approved_by          uuid,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  created_by           uuid,
  deleted_at           timestamptz,
  constraint handover_people check (from_employee_id is distinct from to_employee_id or from_employee_id is null)
);
create index on handovers(vehicle_id, occurred_at desc);

alter table vehicle_assignments
  add constraint vehicle_assignments_handover_fk foreign key (handover_id) references handovers(id);

-- ---------------------------------------------------------------------
-- صيانة سكن العمال
-- ---------------------------------------------------------------------
create sequence housing_no_seq;

create table housing_maintenance (
  id                uuid primary key default gen_random_uuid(),
  op_no             text not null unique default ('HSG-' || lpad(nextval('housing_no_seq')::text, 6, '0')),
  company_id        uuid references companies(id),   -- يُملأ تلقائياً من الموقع إن تُرك فارغاً
  site_id           uuid not null references sites(id),
  payer_company_id  uuid references companies(id),
  work_date         date not null,
  description       text not null,
  contractor        text,
  invoice_no        text,
  subtotal          numeric(12,2) not null default 0 check (subtotal >= 0),
  vat_amount        numeric(12,2) not null default 0 check (vat_amount >= 0),
  total             numeric(12,2) generated always as (subtotal + vat_amount) stored,
  payment_status    payment_status not null default 'unpaid',
  paid_date         date,
  notes             text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid,
  deleted_at        timestamptz
);
create index on housing_maintenance(site_id, work_date desc);

-- ---------------------------------------------------------------------
-- توريد الطعام
-- ---------------------------------------------------------------------
create sequence food_no_seq;

create table food_supplies (
  id                uuid primary key default gen_random_uuid(),
  op_no             text not null unique default ('FD-' || lpad(nextval('food_no_seq')::text, 6, '0')),
  company_id        uuid references companies(id),
  site_id           uuid not null references sites(id),
  payer_company_id  uuid references companies(id),
  supply_date       date not null,
  supplier          text not null,
  description       text not null,
  quantity          numeric(12,3) not null check (quantity > 0),
  unit              text not null,
  unit_price        numeric(12,2) not null check (unit_price >= 0),
  subtotal          numeric(12,2) generated always as (round(quantity * unit_price, 2)) stored,
  vat_amount        numeric(12,2) not null default 0 check (vat_amount >= 0),
  total             numeric(12,2) generated always as (round(quantity * unit_price, 2) + vat_amount) stored,
  invoice_no        text,
  payment_status    payment_status not null default 'unpaid',
  paid_date         date,
  notes             text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid,
  deleted_at        timestamptz
);
create index on food_supplies(site_id, supply_date desc);

-- ---------------------------------------------------------------------
-- المرفقات (الصور والفواتير) — الملف نفسه في Supabase Storage
-- ---------------------------------------------------------------------
create table attachments (
  id            uuid primary key default gen_random_uuid(),
  entity_type   text not null check (entity_type in (
                  'vehicle','employee','document','authorization','oil_change','maintenance',
                  'accident','handover','housing_maintenance','food_supply')),
  entity_id     uuid not null,
  category      text not null check (category in (
                  'oil_invoice','maintenance_invoice','repair_photo','accident_photo','accident_invoice',
                  'handover_photo_before','handover_photo_after','handover_signed_form',
                  'vehicle_photo','document_image','authorization_image',
                  'housing_invoice','food_invoice','other')),
  file_name     text not null,
  storage_path  text not null unique,
  mime_type     text,
  size_bytes    bigint check (size_bytes >= 0),
  doc_date      date,
  -- حساسية الملف تُشتق من نوعه: الفواتير تتطلب صلاحية invoices، وصور الوثائق الشخصية تتطلب view_sensitive
  sensitivity   text generated always as (
                  case
                    when category in ('oil_invoice','maintenance_invoice','accident_invoice','housing_invoice','food_invoice') then 'invoice'
                    when category = 'document_image' and entity_type in ('employee','document') then 'personal'
                    else 'normal'
                  end) stored,
  uploaded_at   timestamptz not null default now(),
  uploaded_by   uuid,
  notes         text,
  deleted_at    timestamptz
);
create index on attachments(entity_type, entity_id);

-- ---------------------------------------------------------------------
-- سجل التدقيق
-- ---------------------------------------------------------------------
create table audit_log (
  id           bigint generated always as identity primary key,
  table_name   text not null,
  record_id    text,
  action       text not null check (action in ('INSERT','UPDATE','DELETE','ARCHIVE','RESTORE','IMPORT','LOGIN')),
  changed_by   uuid,
  changed_at   timestamptz not null default now(),
  old_data     jsonb,
  new_data     jsonb,
  changes      jsonb   -- الحقول التي تغيّرت فقط: {"field": {"old":..,"new":..}}
);
create index on audit_log(table_name, record_id);
create index on audit_log(changed_at desc);

-- ---------------------------------------------------------------------
-- دفعات استيراد Excel (للمعاينة قبل الاعتماد)
-- ---------------------------------------------------------------------
create table import_batches (
  id            uuid primary key default gen_random_uuid(),
  target_table  text not null,
  file_name     text,
  status        text not null default 'preview' check (status in ('preview','committed','cancelled')),
  summary       jsonb,       -- {new: n, updated: n, rejected: n, errors: [...]}
  created_at    timestamptz not null default now(),
  created_by    uuid,
  committed_at  timestamptz
);

-- =====================================================================
-- المرحلة الأولى — الملف 2: الدوال والمشغلات (Triggers) والحسابات والعروض
-- =====================================================================

-- ---------------------------------------------------------------------
-- دوال مساعدة: التاريخ والتوقيت والتنسيق
-- ---------------------------------------------------------------------

-- تاريخ اليوم بتوقيت السعودية (لا يتأثر بتوقيت الخادم)
create or replace function app_today() returns date
language sql stable as $$ select (now() at time zone 'Asia/Riyadh')::date $$;

-- عرض التاريخ بصيغة YYYY/MM/DD
create or replace function fmt_date(d date) returns text
language sql immutable as $$ select to_char(d, 'YYYY/MM/DD') $$;

-- عرض التاريخ والوقت بصيغة YYYY/MM/DD HH:mm بتوقيت الرياض
create or replace function fmt_datetime(t timestamptz) returns text
language sql stable as $$ select to_char(t at time zone 'Asia/Riyadh', 'YYYY/MM/DD HH24:MI') $$;

-- قراءة تاريخ مُدخل بصيغة YYYY/MM/DD أو YYYY-MM-DD مع رفض التواريخ غير الصحيحة
create or replace function parse_app_date(s text) returns date
language plpgsql immutable as $$
declare d date; t text := btrim(s);
begin
  if t is null or t = '' then return null; end if;
  -- تحويل الأرقام العربية الهندية إلى غربية
  t := translate(t, '٠١٢٣٤٥٦٧٨٩', '0123456789');
  if t !~ '^[0-9]{4}[/-][0-9]{2}[/-][0-9]{2}$' then
    raise exception 'INVALID_DATE_FORMAT: % (expected YYYY/MM/DD)', s using errcode = '22007';
  end if;
  begin
    d := replace(t, '/', '-')::date;
  exception when others then
    d := null;
  end;
  -- نتحقق أيضاً أن التاريخ لم "يُصحَّح" تلقائياً إلى يوم آخر
  if d is null or to_char(d, 'YYYY-MM-DD') <> replace(t, '/', '-') then
    raise exception 'INVALID_DATE: % does not exist in the calendar', s using errcode = '22008';
  end if;
  return d;
end $$;

-- ---------------------------------------------------------------------
-- المستخدم الحالي والصلاحيات
-- ---------------------------------------------------------------------
create or replace function current_uid() returns uuid
language sql stable as $$ select auth.uid() $$;

create or replace function is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select is_admin and is_active from profiles where user_id = auth.uid()), false)
$$;

create or replace function has_perm(p app_permission) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from profiles pr
    where pr.user_id = auth.uid() and pr.is_active
      and (pr.is_admin or exists (select 1 from user_permissions up
                                  where up.user_id = pr.user_id and up.permission = p))
  )
$$;

-- ---------------------------------------------------------------------
-- الإعدادات
-- ---------------------------------------------------------------------
create or replace function setting_int(k text, dflt int) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((select (value #>> '{}')::int from app_settings where key = k), dflt)
$$;

create or replace function doc_alert_days() returns int[]
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select array_agg(x::int order by x::int desc) from app_settings, jsonb_array_elements_text(value) x
      where key = 'doc_alert_days'),
    array[90,60,30,7])
$$;

-- ---------------------------------------------------------------------
-- مشغلات عامة
-- ---------------------------------------------------------------------
create or replace function trg_set_updated_at() returns trigger
language plpgsql as $$ begin new.updated_at := now(); return new; end $$;

-- منع الحذف الفعلي: السجلات تُؤرشف عبر deleted_at للحفاظ على التاريخ
create or replace function trg_block_delete() returns trigger
language plpgsql as $$
begin
  raise exception 'DELETE_NOT_ALLOWED: records in % cannot be deleted; archive instead', tg_table_name
    using errcode = '42501';
end $$;

-- سجل التدقيق العام
create or replace function trg_audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  o jsonb; n jsonb; diff jsonb := '{}'::jsonb; k text; act text := tg_op; rid text;
begin
  if tg_op in ('UPDATE','DELETE') then o := to_jsonb(old); end if;
  if tg_op in ('INSERT','UPDATE') then n := to_jsonb(new); end if;

  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(n) loop
      if k not in ('updated_at') and (o -> k) is distinct from (n -> k) then
        diff := diff || jsonb_build_object(k, jsonb_build_object('old', o -> k, 'new', n -> k));
      end if;
    end loop;
    if diff = '{}'::jsonb then return new; end if;   -- لا تغيير فعلي
    if diff ? 'deleted_at' then
      act := case when n ->> 'deleted_at' is null then 'RESTORE' else 'ARCHIVE' end;
    end if;
  end if;

  rid := coalesce(n, o) ->> (case when coalesce(n, o) ? 'id' then 'id'
                                   when coalesce(n, o) ? 'employee_id' then 'employee_id'
                                   when coalesce(n, o) ? 'user_id' then 'user_id'
                                   else 'key' end);

  -- لا نخزن القيم الحساسة نصاً كاملاً في سجل التدقيق
  if tg_table_name = 'employee_private' then
    o := o - 'iqama_no' - 'mobile' - 'driving_license_no';
    n := n - 'iqama_no' - 'mobile' - 'driving_license_no';
    diff := (select coalesce(jsonb_object_agg(key, '"(sensitive value changed)"'::jsonb), '{}'::jsonb)
             from jsonb_each(diff) where key in ('iqama_no','mobile','driving_license_no'))
            || (diff - 'iqama_no' - 'mobile' - 'driving_license_no');
  end if;

  insert into audit_log(table_name, record_id, action, changed_by, old_data, new_data, changes)
  values (tg_table_name, rid,
          case when coalesce(current_setting('app.import_batch', true), '') <> '' and act in ('INSERT','UPDATE')
               then 'IMPORT' else act end,
          auth.uid(), o, n, nullif(diff, '{}'::jsonb));
  return coalesce(new, old);
end $$;

-- ---------------------------------------------------------------------
-- المواقع: الاحتفاظ بتاريخ تغيير الاسم أو الشركة التابع لها
-- ---------------------------------------------------------------------
create or replace function trg_site_history() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.name is distinct from old.name then
    insert into site_history(site_id, field, old_value, new_value, changed_by)
    values (new.id, 'name', old.name, new.name, auth.uid());
  end if;
  if new.company_id is distinct from old.company_id then
    insert into site_history(site_id, field, old_value, new_value, changed_by)
    values (new.id, 'company_id', old.company_id::text, new.company_id::text, auth.uid());
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------
-- السيارات: حماية العداد + السجل التاريخي + فترات المسؤولية
-- ---------------------------------------------------------------------
create or replace function trg_vehicle_before() returns trigger
language plpgsql as $$
begin
  if new.odometer < 0 then
    raise exception 'ODOMETER_NEGATIVE: negative odometer reading not allowed' using errcode = '23514';
  end if;
  if tg_op = 'INSERT' then
    if new.odometer > 0 and new.odometer_updated_at is null then new.odometer_updated_at := now(); end if;
    return new;
  end if;

  if new.odometer is distinct from old.odometer then
    if new.odometer < old.odometer
       and coalesce(current_setting('app.odometer_correction', true), '') <> 'on' then
      raise exception 'ODOMETER_DECREASE: new reading % is lower than last recorded reading %; confirmation required',
        new.odometer, old.odometer
        using errcode = 'P0001', hint = 'use correct_odometer() after user confirmation';
    end if;
    new.odometer_updated_at := now();
  end if;
  return new;
end $$;

create or replace function vehicle_ref_label(field text, val text) returns text
language plpgsql stable security definer set search_path = public as $$
begin
  if val is null then return null; end if;
  return case field
    when 'owner_company_id'  then (select name from companies where id = val::uuid)
    when 'site_id'           then (select name from sites where id = val::uuid)
    when 'current_driver_id' then (select full_name || ' (' || code || ')' from employees where id = val::uuid)
    else val end;
end $$;

create or replace function trg_vehicle_after() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  f text; ov text; nv text;
  ho uuid := nullif(current_setting('app.handover_id', true), '')::uuid;
  src odometer_source := coalesce(nullif(current_setting('app.odometer_source', true), ''), 'manual')::odometer_source;
begin
  if tg_op = 'INSERT' then
    if new.current_driver_id is not null then
      insert into vehicle_assignments(vehicle_id, employee_id, handover_id) values (new.id, new.current_driver_id, ho);
    end if;
    if new.odometer > 0 then
      insert into odometer_readings(vehicle_id, reading, source, created_by) values (new.id, new.odometer, 'manual', auth.uid());
    end if;
    return new;
  end if;

  -- السجل التاريخي للحقول المهمة
  foreach f in array array['current_driver_id','site_id','owner_company_id','op_status','location_status','plate_no'] loop
    execute format('select ($1).%I::text, ($2).%I::text', f, f) into ov, nv using old, new;
    if ov is distinct from nv then
      insert into vehicle_field_history(vehicle_id, field, old_value, new_value, old_label, new_label, changed_by)
      values (new.id, f, ov, nv, vehicle_ref_label(f, ov), vehicle_ref_label(f, nv), auth.uid());
    end if;
  end loop;

  -- فترات المسؤولية: إغلاق السابقة وفتح الجديدة دون حذف أي شيء
  if new.current_driver_id is distinct from old.current_driver_id then
    update vehicle_assignments set end_at = now()
     where vehicle_id = new.id and end_at is null;
    if new.current_driver_id is not null then
      insert into vehicle_assignments(vehicle_id, employee_id, handover_id)
      values (new.id, new.current_driver_id, ho);
    end if;
  end if;

  -- توثيق قراءة العداد
  if new.odometer is distinct from old.odometer then
    insert into odometer_readings(vehicle_id, reading, source, reason, created_by)
    values (new.id, new.odometer, src, nullif(current_setting('app.odometer_reason', true), ''), auth.uid());
  end if;
  return new;
end $$;

-- تحديث العداد من عملية (زيت/صيانة/حادث/تسليم): يرفع القراءة فقط إن كانت أعلى
create or replace function bump_odometer(p_vehicle uuid, p_reading int, p_source odometer_source) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_reading is null then return; end if;
  perform set_config('app.odometer_source', p_source::text, true);
  update vehicles set odometer = p_reading where id = p_vehicle and odometer < p_reading;
  perform set_config('app.odometer_source', '', true);
end $$;

-- تصحيح العداد بقراءة أقل — بعد تأكيد صريح من المستخدم وسبب مكتوب
create or replace function correct_odometer(p_vehicle uuid, p_reading int, p_reason text) returns void
language plpgsql as $$
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_reading < 0 then raise exception 'ODOMETER_NEGATIVE: negative odometer reading not allowed' using errcode = '23514'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'REASON_REQUIRED: a correction reason is required'; end if;
  perform set_config('app.odometer_correction', 'on', true);
  perform set_config('app.odometer_source', 'correction', true);
  perform set_config('app.odometer_reason', p_reason, true);
  update vehicles set odometer = p_reading where id = p_vehicle;
  if not found then raise exception 'VEHICLE_NOT_FOUND'; end if;
  perform set_config('app.odometer_correction', '', true);
  perform set_config('app.odometer_source', '', true);
  perform set_config('app.odometer_reason', '', true);
end $$;

-- ---------------------------------------------------------------------
-- لقطة الموقع والشركة المالكة وقت العملية (حتى تبقى تقارير المواقع صحيحة بعد نقل السيارة)
-- ---------------------------------------------------------------------
create or replace function trg_vehicle_op_snapshot() returns trigger
language plpgsql security definer set search_path = public as $$
declare v vehicles%rowtype;
begin
  select * into v from vehicles where id = new.vehicle_id;
  if not found then raise exception 'VEHICLE_NOT_FOUND'; end if;
  if tg_op = 'INSERT' or new.vehicle_id is distinct from old.vehicle_id then
    new.site_id          := coalesce(new.site_id, v.site_id);
    new.owner_company_id := coalesce(new.owner_company_id, v.owner_company_id);
  end if;
  if tg_table_name = 'oil_changes' then
    if new.interval_km is null then new.interval_km := v.oil_interval_km; end if;
  end if;
  return new;
end $$;

create or replace function trg_vehicle_op_bump() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.deleted_at is null then
    perform bump_odometer(new.vehicle_id, new.odometer,
      case tg_table_name when 'oil_changes' then 'oil_change' when 'maintenance' then 'maintenance'
                         when 'accidents' then 'accident' else 'manual' end::odometer_source);
  end if;
  return new;
end $$;

-- السكن والطعام: الشركة تُملأ من الموقع إن لم تُحدد
create or replace function trg_fill_company_from_site() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.company_id is null then
    select company_id into new.company_id from sites where id = new.site_id;
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------
-- الصيانة: إعادة احتساب الإجماليات من البنود
-- ---------------------------------------------------------------------
create or replace function recalc_maintenance(p_id uuid) returns void
language sql security definer set search_path = public as $$
  update maintenance m set
    parts_cost = coalesce((select sum(line_total) from maintenance_items i where i.maintenance_id = m.id and i.deleted_at is null and i.kind = 'part'), 0),
    labor_cost = coalesce((select sum(line_total) from maintenance_items i where i.maintenance_id = m.id and i.deleted_at is null and i.kind = 'labor'), 0),
    other_cost = coalesce((select sum(line_total) from maintenance_items i where i.maintenance_id = m.id and i.deleted_at is null and i.kind = 'other'), 0)
  where m.id = p_id
$$;

create or replace function trg_maintenance_items_recalc() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform recalc_maintenance(new.maintenance_id);
  if tg_op = 'UPDATE' and old.maintenance_id <> new.maintenance_id then
    perform recalc_maintenance(old.maintenance_id);
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------
-- نماذج التسليم: تعبئة تلقائية + الاعتماد يحدّث المسؤول الحالي + قفل النموذج المعتمد
-- ---------------------------------------------------------------------
create or replace function trg_handover_before() returns trigger
language plpgsql security definer set search_path = public as $$
declare v vehicles%rowtype;
begin
  if tg_op = 'UPDATE' and old.state <> 'draft' then
    -- النموذج المعتمد/الملغى لا يُعدّل (يُسمح بالأرشفة فقط للمسؤول)
    if not (is_admin() and new.deleted_at is distinct from old.deleted_at
            and (to_jsonb(new) - 'deleted_at' - 'updated_at') = (to_jsonb(old) - 'deleted_at' - 'updated_at')) then
      raise exception 'HANDOVER_LOCKED: form % is approved and cannot be edited; create a new form', old.form_no
        using errcode = 'P0001';
    end if;
    return new;
  end if;

  select * into v from vehicles where id = new.vehicle_id;
  new.site_id := coalesce(new.site_id, v.site_id);
  new.company_id := coalesce(new.company_id, (select company_id from sites where id = new.site_id));
  if tg_op = 'INSERT' and new.from_employee_id is null then
    new.from_employee_id := v.current_driver_id;
  end if;

  if new.state = 'approved' and (tg_op = 'INSERT' or old.state = 'draft') then
    new.approved_at := now();
    new.approved_by := auth.uid();
  end if;
  return new;
end $$;

create or replace function trg_handover_after() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.state = 'approved' and (tg_op = 'INSERT' or old.state = 'draft') then
    perform set_config('app.handover_id', new.id::text, true);
    update vehicles set current_driver_id = new.to_employee_id
     where id = new.vehicle_id and current_driver_id is distinct from new.to_employee_id;
    perform set_config('app.handover_id', '', true);
    perform bump_odometer(new.vehicle_id, new.odometer, 'handover');
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------
-- الملف الشخصي يُنشأ تلقائياً عند إنشاء مستخدم في Supabase Auth
-- أول مستخدم يُنشأ في النظام يصبح المسؤول (Admin) تلقائياً.
-- ---------------------------------------------------------------------
create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles(user_id, email, full_name, is_admin)
  values (new.id, new.email,
          coalesce(new.raw_user_meta_data ->> 'full_name', split_part(new.email, '@', 1)),
          not exists (select 1 from profiles where is_admin));
  return new;
end $$;

-- =====================================================================
-- ربط المشغلات
-- =====================================================================
do $$
declare t text;
begin
  -- updated_at
  foreach t in array array['companies','sites','employees','employee_private','vehicles','authorizations','documents',
                           'oil_changes','maintenance','accidents','handovers','housing_maintenance','food_supplies','profiles'] loop
    execute format('create trigger set_updated_at before update on %I for each row execute function trg_set_updated_at()', t);
  end loop;

  -- منع الحذف الفعلي
  foreach t in array array['companies','sites','employees','employee_private','vehicles','vehicle_assignments','vehicle_field_history',
                           'odometer_readings','authorizations','documents','oil_changes','maintenance','maintenance_items',
                           'accidents','handovers','housing_maintenance','food_supplies','attachments','audit_log','site_history'] loop
    execute format('create trigger block_delete before delete on %I for each row execute function trg_block_delete()', t);
  end loop;

  -- سجل التدقيق
  foreach t in array array['companies','sites','employees','employee_private','vehicles','authorizations','documents',
                           'oil_changes','maintenance','maintenance_items','accidents','handovers','housing_maintenance',
                           'food_supplies','attachments','profiles','user_permissions','app_settings'] loop
    execute format('create trigger audit after insert or update or delete on %I for each row execute function trg_audit()', t);
  end loop;

  -- لقطة الموقع/الشركة وتحديث العداد
  foreach t in array array['oil_changes','maintenance','accidents'] loop
    execute format('create trigger op_snapshot before insert or update on %I for each row execute function trg_vehicle_op_snapshot()', t);
    execute format('create trigger op_bump after insert or update of odometer on %I for each row execute function trg_vehicle_op_bump()', t);
  end loop;

  foreach t in array array['housing_maintenance','food_supplies'] loop
    execute format('create trigger fill_company before insert or update of site_id on %I for each row execute function trg_fill_company_from_site()', t);
  end loop;
end $$;

create trigger site_history after update on sites for each row execute function trg_site_history();
create trigger vehicle_before before insert or update on vehicles for each row execute function trg_vehicle_before();
create trigger vehicle_after  after  insert or update on vehicles for each row execute function trg_vehicle_after();
create trigger items_recalc after insert or update on maintenance_items for each row execute function trg_maintenance_items_recalc();
create trigger handover_before before insert or update on handovers for each row execute function trg_handover_before();
create trigger handover_after  after  insert or update on handovers for each row execute function trg_handover_after();
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- =====================================================================
-- العروض (Views) — تحترم صلاحيات المستخدم (security_invoker)
-- =====================================================================

-- حالة التفويض للسائق الحالي لكل سيارة (لا يُفترض أن السائق مفوّض تلقائياً)
create or replace view v_vehicle_authorization with (security_invoker = true) as
select
  v.id as vehicle_id,
  v.current_driver_id as employee_id,
  a.id as authorization_id,
  a.auth_no, a.issue_date, a.expiry_date, a.is_authorized,
  case when a.expiry_date is not null then a.expiry_date - app_today() end as days_left,
  case
    when v.current_driver_id is null then 'no_driver'
    when a.id is null               then 'missing'          -- غير متوفر
    when not a.is_authorized        then 'not_authorized'   -- غير مفوض
    when a.expiry_date is null      then 'no_date'          -- لا يوجد تاريخ مسجل
    when a.expiry_date < app_today() then 'expired'         -- منتهٍ
    else 'valid'                                            -- ساري
  end as status
from vehicles v
left join lateral (
  select * from authorizations x
  where x.vehicle_id = v.id and x.employee_id = v.current_driver_id and x.deleted_at is null
  order by x.expiry_date desc nulls last, x.created_at desc
  limit 1
) a on true
where v.deleted_at is null;

-- عرض موحّد لحالة كل الوثائق الحالية (آخر وثيقة لكل نوع) + الوثائق الناقصة
create or replace view v_document_status with (security_invoker = true) as
with req as (
  -- وثائق السيارة المطلوبة
  select 'vehicle'::text as owner_type, v.id as owner_id, t.dt::text as doc_type,
         v.code || ' — ' || v.plate_no as subject_label, v.site_id, s.company_id, v.owner_company_id
  from vehicles v
  left join sites s on s.id = v.site_id
  cross join (values ('registration'), ('periodic_inspection')) t(dt)
  where v.deleted_at is null
  union all
  -- الإقامة لكل موظف على رأس العمل، والرخصة لكل سائق حالي أو من سُجلت له رخصة
  select 'employee', e.id, t.dt, e.full_name || ' (' || e.code || ')', e.site_id, e.company_id, null
  from employees e
  cross join (values ('iqama'), ('driving_license')) t(dt)
  where e.deleted_at is null and e.status <> 'terminated'
    and (t.dt = 'iqama'
         or exists (select 1 from vehicles v where v.current_driver_id = e.id and v.deleted_at is null)
         or exists (select 1 from documents d where d.employee_id = e.id and d.doc_type = 'driving_license' and d.deleted_at is null))
),
docs as (
  select r.*, d.id as record_id, d.doc_no, d.issue_date, d.expiry_date, null::boolean as is_authorized
  from req r
  left join lateral (
    select * from documents d
    where d.doc_type::text = r.doc_type and d.deleted_at is null
      and ((r.owner_type = 'vehicle' and d.vehicle_id = r.owner_id) or (r.owner_type = 'employee' and d.employee_id = r.owner_id))
    order by d.expiry_date desc nulls last, d.created_at desc limit 1
  ) d on true
  union all
  -- التفويض للسائق الحالي
  select 'vehicle', v.id, 'authorization', v.code || ' — ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         va.authorization_id, va.auth_no, va.issue_date, va.expiry_date, va.is_authorized
  from vehicles v
  join v_vehicle_authorization va on va.vehicle_id = v.id
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.current_driver_id is not null
)
select
  owner_type, owner_id, doc_type, subject_label, site_id, company_id, owner_company_id,
  record_id, doc_no, issue_date, expiry_date,
  expiry_date - app_today() as days_left,
  case
    when record_id is null                          then 'missing'
    when is_authorized = false                      then 'not_authorized'
    when expiry_date is null                        then 'no_date'
    when expiry_date < app_today()                  then 'expired'
    when expiry_date - app_today() <= (doc_alert_days())[1] then 'expiring'
    else 'valid'
  end as status,
  -- مستوى التنبيه: أصغر فترة (90/60/30/7) تشمل الأيام المتبقية
  (select min(x) from unnest(doc_alert_days()) x
    where expiry_date is not null and expiry_date >= app_today() and expiry_date - app_today() <= x) as alert_level
from docs;

-- حالة تغيير الزيت لكل سيارة
create or replace view v_vehicle_oil_status with (security_invoker = true) as
select
  v.id as vehicle_id,
  o.id as last_oil_change_id,
  o.change_date as last_change_date,
  o.odometer as last_change_odometer,
  coalesce(o.interval_km, v.oil_interval_km) as interval_km,
  o.next_odometer,
  v.odometer as current_odometer,
  o.next_odometer - v.odometer as remaining_km,
  case
    when o.id is null then 'no_record'
    when o.next_odometer - v.odometer > setting_int('oil_warning_km', 1000) then 'not_due'   -- لم يحن
    when o.next_odometer - v.odometer > 0 then 'soon'                                        -- اقترب
    when o.next_odometer - v.odometer > -setting_int('oil_overdue_tolerance_km', 500) then 'due' -- حان
    else 'overdue'                                                                           -- تجاوز
  end as status
from vehicles v
left join lateral (
  select * from oil_changes x where x.vehicle_id = v.id and x.deleted_at is null
  order by x.odometer desc, x.change_date desc limit 1
) o on true
where v.deleted_at is null;

-- نظرة شاملة على السيارات (جدول صفحة السيارات)
create or replace view v_vehicles_overview with (security_invoker = true) as
select
  v.*,
  oc.name  as owner_company_name,
  s.name   as site_name,
  s.company_id as site_company_id,
  sc.name  as site_company_name,
  e.full_name as driver_name,
  e.code      as driver_code,
  va.status   as authorization_status,
  va.expiry_date as authorization_expiry,
  oil.next_odometer as oil_next_odometer,
  oil.remaining_km  as oil_remaining_km,
  oil.status        as oil_status,
  nd.doc_type    as nearest_doc_type,
  nd.expiry_date as nearest_doc_expiry,
  nd.days_left   as nearest_doc_days_left
from vehicles v
join companies oc on oc.id = v.owner_company_id
left join sites s on s.id = v.site_id
left join companies sc on sc.id = s.company_id
left join employees e on e.id = v.current_driver_id
left join v_vehicle_authorization va on va.vehicle_id = v.id
left join v_vehicle_oil_status oil on oil.vehicle_id = v.id
left join lateral (
  select ds.doc_type, ds.expiry_date, ds.days_left from v_document_status ds
  where ds.owner_type = 'vehicle' and ds.owner_id = v.id and ds.expiry_date is not null
  order by ds.expiry_date limit 1
) nd on true
where v.deleted_at is null;

-- كل المصروفات في عرض واحد (أساس التقارير الشهرية والسنوية)
create or replace view v_expenses with (security_invoker = true) as
select 'oil_change'::text as category, o.id as record_id, o.oil_no as ref_no, o.change_date as expense_date,
       o.vehicle_id, o.site_id, s.company_id as site_company_id, o.owner_company_id, o.payer_company_id,
       o.total as subtotal, 0::numeric(12,2) as vat_amount, o.total, o.payment_status
from oil_changes o left join sites s on s.id = o.site_id where o.deleted_at is null
union all
select 'maintenance', m.id, m.maint_no, m.maint_date, m.vehicle_id, m.site_id, s.company_id, m.owner_company_id, m.payer_company_id,
       m.subtotal, m.vat_amount, m.total, m.payment_status
from maintenance m left join sites s on s.id = m.site_id where m.deleted_at is null
union all
select 'accident', a.id, a.accident_no, (a.occurred_at at time zone 'Asia/Riyadh')::date, a.vehicle_id, a.site_id, s.company_id,
       a.owner_company_id, a.payer_company_id, a.total, 0, a.total, a.payment_status
from accidents a left join sites s on s.id = a.site_id where a.deleted_at is null
union all
select 'housing_maintenance', h.id, h.op_no, h.work_date, null, h.site_id, h.company_id, null, h.payer_company_id,
       h.subtotal, h.vat_amount, h.total, h.payment_status
from housing_maintenance h where h.deleted_at is null
union all
select 'food_supply', f.id, f.op_no, f.supply_date, null, f.site_id, f.company_id, null, f.payer_company_id,
       f.subtotal, f.vat_amount, f.total, f.payment_status
from food_supplies f where f.deleted_at is null;

-- المهام التي تحتاج إلى متابعة (لوحة التحكم ومركز التنبيهات)
create or replace view v_followups with (security_invoker = true) as
select
  d.owner_type as subject_type, d.owner_id as subject_id, d.subject_label,
  d.doc_type as alert_type, d.status, d.site_id, d.company_id,
  d.expiry_date as due_date, d.days_left, null::int as km_left,
  case when d.status in ('expired','not_authorized','missing') then 1
       when d.status = 'expiring' and d.days_left <= 7 then 1
       when d.status = 'expiring' then 2 else 3 end as severity
from v_document_status d
where d.status in ('expired','expiring','no_date','missing','not_authorized')
union all
select 'vehicle', o.vehicle_id, v.code || ' — ' || v.plate_no, 'oil_change', o.status, v.site_id, s.company_id,
       null, null, o.remaining_km,
       case when o.status in ('due','overdue') then 1 else 2 end
from v_vehicle_oil_status o
join vehicles v on v.id = o.vehicle_id
left join sites s on s.id = v.site_id
where o.status in ('soon','due','overdue')
union all
select 'vehicle', a.vehicle_id, v.code || ' — ' || v.plate_no, 'accident', a.status::text, a.site_id, s.company_id,
       (a.occurred_at at time zone 'Asia/Riyadh')::date, app_today() - (a.occurred_at at time zone 'Asia/Riyadh')::date, null, 2
from accidents a
join vehicles v on v.id = a.vehicle_id
left join sites s on s.id = a.site_id
where a.deleted_at is null and a.status <> 'completed';

-- =====================================================================
-- إحصاءات لوحة التحكم (مبنية على السجلات الفعلية مع فلاتر)
-- =====================================================================
create or replace function dashboard_stats(
  p_company uuid default null, p_site uuid default null,
  p_year int default null, p_month int default null
) returns jsonb
language plpgsql stable as $$
declare
  y int := coalesce(p_year,  extract(year  from app_today())::int);
  m int := coalesce(p_month, extract(month from app_today())::int);
  d_from date := make_date(y, m, 1);
  d_to   date := (make_date(y, m, 1) + interval '1 month')::date;
  r jsonb;
begin
  with vv as (
    select v.* from v_vehicles_overview v
    where (p_site is null or v.site_id = p_site)
      and (p_company is null or v.site_company_id = p_company)
  ), ex as (
    select * from v_expenses e
    where e.expense_date >= d_from and e.expense_date < d_to
      and (p_site is null or e.site_id = p_site)
      and (p_company is null or e.site_company_id = p_company)
  ), ds as (
    select * from v_document_status d
    where (p_site is null or d.site_id = p_site)
      and (p_company is null or d.company_id = p_company)
  )
  select jsonb_build_object(
    'period',                 fmt_date(d_from) || ' - ' || fmt_date(d_to - 1),
    'vehicles_total',         (select count(*) from vv),
    'vehicles_working',       (select count(*) from vv where op_status = 'working'),
    'vehicles_stopped',       (select count(*) from vv where op_status = 'stopped'),
    'vehicles_maintenance',   (select count(*) from vv where op_status = 'under_maintenance'),
    'vehicles_accident',      (select count(*) from vv where op_status = 'accident_damaged'),
    'vehicles_inside',        (select count(*) from vv where location_status = 'inside_site'),
    'vehicles_outside',       (select count(*) from vv where location_status = 'outside_site'),
    'vehicles_in_workshop',   (select count(*) from vv where location_status = 'in_workshop'),
    'employees_total',        (select count(*) from employees e where e.deleted_at is null and e.status = 'active'
                                 and (p_site is null or e.site_id = p_site) and (p_company is null or e.company_id = p_company)),
    'docs_expired',           (select count(*) from ds where status = 'expired'),
    'docs_expiring_30',       (select count(*) from ds where status in ('expiring','valid') and days_left between 0 and 30),
    'oil_due_soon',           (select count(*) from vv where oil_status in ('soon','due','overdue')),
    'accidents_open',         (select count(*) from accidents a where a.deleted_at is null and a.status <> 'completed'
                                 and a.vehicle_id in (select id from vv)),
    'cost_maintenance_month', (select coalesce(sum(total), 0) from ex where category = 'maintenance'),
    'cost_oil_month',         (select coalesce(sum(total), 0) from ex where category = 'oil_change'),
    'cost_accidents_month',   (select coalesce(sum(total), 0) from ex where category = 'accident'),
    'cost_housing_month',     (select coalesce(sum(total), 0) from ex where category = 'housing_maintenance'),
    'cost_food_month',        (select coalesce(sum(total), 0) from ex where category = 'food_supply'),
    'cost_housing_food_month',(select coalesce(sum(total), 0) from ex where category in ('housing_maintenance','food_supply'))
  ) into r;
  return r;
end $$;

-- =====================================================================
-- المرحلة الأولى — الملف 3: الصلاحيات وسياسات أمان الصفوف (RLS)
-- القاعدة: لا يرى أو يعدّل أحد شيئاً إلا بصلاحية صريحة. المسؤول (Admin) يملك كل الصلاحيات.
-- =====================================================================

-- الزائر غير المسجل لا يصل إلى أي شيء
revoke all on all tables    in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke execute on all functions in schema public from anon, public;

grant usage on schema public to authenticated;
grant select, insert, update on all tables in schema public to authenticated;
grant usage on all sequences in schema public to authenticated;
grant delete on user_permissions to authenticated;   -- سحب صلاحية فقط؛ باقي الجداول لا تُحذف

-- تفعيل RLS على جميع الجداول
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table %I enable row level security', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- الجداول التشغيلية: عرض = view، إضافة = create، تعديل/أرشفة = edit
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['employees','vehicles','authorizations','documents','oil_changes','maintenance',
                           'maintenance_items','accidents','handovers','housing_maintenance','food_supplies'] loop
    execute format('create policy p_select on %I for select to authenticated using (has_perm(''view''))', t);
    execute format('create policy p_insert on %I for insert to authenticated with check (has_perm(''create''))', t);
    execute format('create policy p_update on %I for update to authenticated using (has_perm(''edit'')) with check (has_perm(''edit''))', t);
  end loop;

  -- السجلات التاريخية: قراءة فقط (تُكتب عبر المشغلات)
  foreach t in array array['vehicle_field_history','vehicle_assignments','odometer_readings','site_history'] loop
    execute format('create policy p_select on %I for select to authenticated using (has_perm(''view''))', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- البيانات الحساسة للموظف (الإقامة، الجوال، الرخصة)
-- ---------------------------------------------------------------------
create policy p_select on employee_private for select to authenticated
  using (has_perm('view_sensitive'));
create policy p_insert on employee_private for insert to authenticated
  with check (has_perm('create') and has_perm('view_sensitive'));
create policy p_update on employee_private for update to authenticated
  using (has_perm('edit') and has_perm('view_sensitive'))
  with check (has_perm('edit') and has_perm('view_sensitive'));

-- ---------------------------------------------------------------------
-- المرفقات: الفواتير تتطلب invoices، وصور الوثائق الشخصية تتطلب view_sensitive
-- ---------------------------------------------------------------------
create or replace function can_see_attachment(sens text) returns boolean
language sql stable as $$
  select has_perm('view') and case sens
    when 'invoice'  then has_perm('invoices')
    when 'personal' then has_perm('view_sensitive')
    else true end
$$;

create policy p_select on attachments for select to authenticated
  using (can_see_attachment(sensitivity));
create policy p_insert on attachments for insert to authenticated
  with check ((has_perm('create') or has_perm('invoices')) and can_see_attachment(sensitivity));
create policy p_update on attachments for update to authenticated
  using (has_perm('edit') and can_see_attachment(sensitivity))
  with check (has_perm('edit') and can_see_attachment(sensitivity));

-- ---------------------------------------------------------------------
-- الشركات والمواقع والإعدادات: التعديل لمن يملك settings
-- ---------------------------------------------------------------------
create policy p_select on companies    for select to authenticated using (has_perm('view'));
create policy p_insert on companies    for insert to authenticated with check (has_perm('settings'));
create policy p_update on companies    for update to authenticated using (has_perm('settings')) with check (has_perm('settings'));
create policy p_select on sites        for select to authenticated using (has_perm('view'));
create policy p_insert on sites        for insert to authenticated with check (has_perm('settings'));
create policy p_update on sites        for update to authenticated using (has_perm('settings')) with check (has_perm('settings'));
create policy p_select on app_settings for select to authenticated using (has_perm('view'));
create policy p_insert on app_settings for insert to authenticated with check (has_perm('settings'));
create policy p_update on app_settings for update to authenticated using (has_perm('settings')) with check (has_perm('settings'));

-- ---------------------------------------------------------------------
-- المستخدمون والصلاحيات
-- ---------------------------------------------------------------------
create policy p_select on profiles for select to authenticated
  using (user_id = auth.uid() or has_perm('manage_users'));
create policy p_update on profiles for update to authenticated
  using (has_perm('manage_users')) with check (has_perm('manage_users'));

create policy p_select on user_permissions for select to authenticated
  using (user_id = auth.uid() or has_perm('manage_users'));
create policy p_insert on user_permissions for insert to authenticated
  with check (has_perm('manage_users'));
create policy p_delete on user_permissions for delete to authenticated
  using (has_perm('manage_users'));

-- لا يمنح صفة المسؤول أو يسحبها إلا مسؤول، ولا يمكن تعطيل آخر مسؤول نشط
create or replace function trg_protect_admin() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (new.is_admin is distinct from old.is_admin) and not is_admin() then
    raise exception 'ADMIN_ONLY: only an admin can change admin status' using errcode = '42501';
  end if;
  if old.is_admin and old.is_active and (not new.is_admin or not new.is_active)
     and not exists (select 1 from profiles where is_admin and is_active and user_id <> old.user_id) then
    raise exception 'LAST_ADMIN: the last active admin cannot be disabled or demoted';
  end if;
  return new;
end $$;
create trigger protect_admin before update on profiles for each row execute function trg_protect_admin();

-- صلاحية manage_users لا تكفي لمنح manage_users لغيره؛ هذا للمسؤول فقط
create or replace function trg_protect_grant() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(new.permission, old.permission) = 'manage_users' and not is_admin() then
    raise exception 'ADMIN_ONLY: only an admin can grant manage_users' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' then new.granted_by := auth.uid(); return new; end if;
  return old;
end $$;
create trigger protect_grant before insert or delete on user_permissions for each row execute function trg_protect_grant();

-- ---------------------------------------------------------------------
-- سجل التدقيق: قراءة فقط للمسؤول ومدير المستخدمين، ولا يُعدّل أبداً
-- ---------------------------------------------------------------------
create policy p_select on audit_log for select to authenticated
  using (is_admin() or has_perm('manage_users'));
revoke insert, update on audit_log from authenticated;

-- ---------------------------------------------------------------------
-- دفعات الاستيراد
-- ---------------------------------------------------------------------
create policy p_select on import_batches for select to authenticated using (has_perm('import'));
create policy p_insert on import_batches for insert to authenticated with check (has_perm('import'));
create policy p_update on import_batches for update to authenticated using (has_perm('import')) with check (has_perm('import'));

-- العروض
grant select on v_vehicle_authorization, v_document_status, v_vehicle_oil_status,
                v_vehicles_overview, v_expenses, v_followups to authenticated;

-- الدوال المتاحة للتطبيق
grant execute on function app_today(), fmt_date(date), fmt_datetime(timestamptz), parse_app_date(text),
                         has_perm(app_permission), is_admin(), correct_odometer(uuid, int, text),
                         dashboard_stats(uuid, uuid, int, int), can_see_attachment(text),
                         setting_int(text, int), doc_alert_days(), current_uid()
  to authenticated;
-- الدوال الداخلية لا تُستدعى مباشرة من التطبيق
revoke execute on function bump_odometer(uuid, int, odometer_source), recalc_maintenance(uuid) from public, authenticated;

-- =====================================================================
-- المرحلة الأولى — الملف 4: التخزين الدائم للصور والفواتير (Supabase Storage)
-- حاوية خاصة (غير عامة). مسار الملف: {entity_type}/{entity_id}/{uuid}-{اسم الملف}
-- الوصول للملف نفسه مشروط بوجود سجل مرفق يراه المستخدم حسب صلاحياته.
-- =====================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('attachments', 'attachments', false, 20971520,  -- 20 ميجابايت للملف
        array['image/jpeg','image/png','image/heic','image/heif','image/webp','application/pdf'])
on conflict (id) do nothing;

-- قراءة/تنزيل: فقط إذا كان المستخدم يرى سجل المرفق المرتبط (تطبَّق عليه RLS للمرفقات)
create policy attachments_read on storage.objects for select to authenticated
  using (bucket_id = 'attachments'
         and exists (select 1 from public.attachments a where a.storage_path = storage.objects.name));

-- رفع: لمن يملك صلاحية الإضافة أو إدارة الفواتير
create policy attachments_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'attachments' and (public.has_perm('create') or public.has_perm('invoices')));

-- لا تعديل ولا حذف للملفات من التطبيق؛ الأرشفة تتم على سجل المرفق فقط
-- (لا توجد سياسات update/delete ⇒ ممنوعة)

-- =====================================================================
-- المرحلة الأولى — الملف 5: البيانات الأساسية (الشركات والمواقع والإعدادات)
-- يمكن تعديل الأسماء لاحقاً من صفحة الإعدادات دون فقدان السجلات (الربط بالمعرّف لا بالاسم).
-- =====================================================================

insert into companies (id, name) values
  ('11111111-1111-1111-1111-111111111111', 'شركة روى الرمال الزراعية'),
  ('22222222-2222-2222-2222-222222222222', 'شركة عبد الرحمن الفهاد');

insert into sites (company_id, name, kind) values
  ('11111111-1111-1111-1111-111111111111', 'مزرعة الغملاس', 'farm'),
  ('11111111-1111-1111-1111-111111111111', 'مزرعة البركة',  'farm'),
  ('11111111-1111-1111-1111-111111111111', 'مزرعة ارم',     'farm'),
  ('22222222-2222-2222-2222-222222222222', 'مشتل الغملاس',  'nursery');

insert into app_settings (key, value, description) values
  ('doc_alert_days',           '[90, 60, 30, 7]', 'فترات التنبيه قبل انتهاء الوثائق بالأيام'),
  ('oil_default_interval_km',  '10000',           'فترة تغيير الزيت الافتراضية بالكيلومتر'),
  ('oil_warning_km',           '1000',            'التنبيه عند بقاء هذه المسافة أو أقل لتغيير الزيت'),
  ('oil_overdue_tolerance_km', '500',             'بعد تجاوز الموعد بهذه المسافة تصبح الحالة "تجاوز موعد التغيير"'),
  ('default_vat_rate',         '0.15',            'نسبة ضريبة القيمة المضافة الافتراضية'),
  ('currency',                 '"SAR"',           'العملة'),
  ('timezone',                 '"Asia/Riyadh"',   'التوقيت المحلي'),
  ('date_format',              '"YYYY/MM/DD"',    'صيغة عرض التاريخ');


-- Phase 8 hardening (safe to run more than once).
-- Functions created after the general revoke in 0003 kept the default EXECUTE grant for anon/public.
-- They are harmless (trigger functions cannot be called directly; can_see_attachment returns false
-- for anon), but nothing in public should be callable by a signed-out visitor.
revoke execute on function public.can_see_attachment(text), public.trg_protect_admin(), public.trg_protect_grant() from public, anon;
grant execute on function public.can_see_attachment(text) to authenticated;
-- Re-assert: signed-out visitors have no access to any table, view, sequence or function in public.
revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke execute on all functions in schema public from anon;
-- Future objects created by migrations will not be granted to anon automatically.
alter default privileges in schema public revoke all on tables from anon;
alter default privileges in schema public revoke all on sequences from anon;
alter default privileges in schema public revoke execute on functions from anon;
-- Supabase grants ALL (incl. DELETE and TRUNCATE) on new tables to authenticated by default.
-- Records are never deleted in this system (archive only), so remove those rights at the privilege level too
-- (RLS already blocks row deletes; TRUNCATE is not covered by RLS, so it is revoked explicitly).
revoke delete, truncate, references, trigger on all tables in schema public from authenticated;
grant delete on public.user_permissions to authenticated;
revoke insert, update on public.audit_log from authenticated;
revoke insert, update, delete, truncate, references, trigger on
  public.v_vehicle_authorization, public.v_document_status, public.v_vehicle_oil_status,
  public.v_vehicles_overview, public.v_expenses, public.v_followups from authenticated;
alter default privileges in schema public revoke delete, truncate, references, trigger on tables from authenticated;
select 'HARDENING_OK' as result;

-- =====================================================================
-- 0007: Maintenance requests (replaces the "periodic maintenance" screen in the app;
-- the existing maintenance table and all its records stay untouched).
-- ASCII only so it can be pasted safely from a phone. Safe to run once on an existing project.
-- =====================================================================

-- New permission: approve or reject maintenance requests (used only inside function bodies below).
alter type app_permission add value if not exists 'approve_maintenance';

create sequence if not exists maint_request_no_seq;

-- Permission check by name (text), so this script can use the permission added above in the same run.
create or replace function has_perm_text(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from profiles pr
    where pr.user_id = auth.uid() and pr.is_active
      and (pr.is_admin or exists (select 1 from user_permissions up
                                  where up.user_id = pr.user_id and up.permission::text = p))
  )
$$;
revoke execute on function has_perm_text(text) from public, anon;
grant execute on function has_perm_text(text) to authenticated;

create table if not exists maintenance_requests (
  id                  uuid primary key default gen_random_uuid(),
  request_no          text not null unique default ('MR-' || lpad(nextval('maint_request_no_seq')::text, 6, '0')),
  request_date        date not null default app_today(),
  site_id             uuid references sites(id),            -- project / site linked to the vehicle
  company_id          uuid references companies(id),
  project_text        text,                                 -- free text next to the project
  vehicle_id          uuid references vehicles(id),         -- link to the vehicle file
  equipment_text      text,                                 -- equipment not registered as a vehicle
  plate_no            text,                                 -- copied from the vehicle file or typed
  model               text,                                 -- copied from the vehicle file or typed
  driver_id           uuid references employees(id),
  driver_name         text,
  meter_reading       int check (meter_reading >= 0),
  meter_unit          text not null default 'km' check (meter_unit in ('km', 'hours')),
  fault               text not null check (btrim(fault) <> ''),
  fault_cause         text,
  technician_opinion  text,
  site_notes          text,
  last_change_date    date,
  status              text not null default 'new'
                      check (status in ('new', 'pending_supervisor', 'approved', 'in_progress', 'completed', 'rejected')),
  supervisor_name     text,
  approver_name       text,
  approval_notes      text,
  decided_at          timestamptz,
  decided_by          uuid,
  started_at          timestamptz,
  completed_at        timestamptz,
  maintenance_id      uuid references maintenance(id),      -- optional link to the cost / invoice record
  notes               text,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid default auth.uid(),
  deleted_at          timestamptz,
  constraint mr_subject check (vehicle_id is not null or coalesce(btrim(equipment_text), '') <> '' or coalesce(btrim(plate_no), '') <> '')
);
create index if not exists maintenance_requests_vehicle_idx on maintenance_requests(vehicle_id, request_date desc);
create index if not exists maintenance_requests_status_idx on maintenance_requests(status) where deleted_at is null;

-- Fill from the vehicle file, enforce the status flow, lock approved requests.
create or replace function trg_mr_before() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v vehicles%rowtype;
  locked_keys text[];
  o jsonb; n jsonb; k text;
begin
  if new.vehicle_id is not null and (tg_op = 'INSERT' or new.vehicle_id is distinct from old.vehicle_id) then
    select * into v from vehicles where id = new.vehicle_id;
    if not found then raise exception 'VEHICLE_NOT_FOUND'; end if;
    new.plate_no      := coalesce(nullif(btrim(new.plate_no), ''), v.plate_no);
    new.model         := coalesce(nullif(btrim(new.model), ''), nullif(btrim(concat_ws(' ', v.make, v.model, v.manufacture_year::text)), ''));
    new.site_id       := coalesce(new.site_id, v.site_id);
    new.driver_id     := coalesce(new.driver_id, v.current_driver_id);
    if new.meter_reading is null and new.meter_unit = 'km' and v.odometer > 0 then new.meter_reading := v.odometer; end if;
  end if;
  if new.driver_id is not null and coalesce(btrim(new.driver_name), '') = '' then
    select full_name into new.driver_name from employees where id = new.driver_id;
  end if;
  if new.site_id is not null and (new.company_id is null or (tg_op = 'UPDATE' and new.site_id is distinct from old.site_id)) then
    select company_id into new.company_id from sites where id = new.site_id;
  end if;

  if tg_op = 'INSERT' then
    if new.status not in ('new', 'pending_supervisor') then
      raise exception 'MR_BAD_STATUS: a new request starts as new or pending_supervisor';
    end if;
    new.decided_at := null; new.decided_by := null; new.started_at := null; new.completed_at := null;
    return new;
  end if;

  -- status flow
  if new.status is distinct from old.status then
    if not (
      (old.status = 'new'                and new.status in ('pending_supervisor', 'approved', 'rejected')) or
      (old.status = 'pending_supervisor' and new.status in ('new', 'approved', 'rejected')) or
      (old.status = 'approved'           and new.status in ('in_progress', 'completed')) or
      (old.status = 'in_progress'        and new.status = 'completed')
    ) then
      raise exception 'MR_BAD_TRANSITION: % -> %', old.status, new.status;
    end if;
    if new.status in ('approved', 'rejected') then
      if not has_perm_text('approve_maintenance') then
        raise exception 'MR_APPROVE_DENIED: approving maintenance requests needs the approve_maintenance permission' using errcode = '42501';
      end if;
      if coalesce(btrim(new.approver_name), '') = '' then
        raise exception 'MR_APPROVER_REQUIRED: approver name is required';
      end if;
      if new.status = 'rejected' and coalesce(btrim(new.approval_notes), '') = '' then
        raise exception 'MR_REASON_REQUIRED: a rejection reason is required';
      end if;
      new.decided_at := now(); new.decided_by := auth.uid();
    end if;
    if new.status = 'in_progress' then new.started_at := coalesce(new.started_at, now()); end if;
    if new.status = 'completed' then
      new.started_at := coalesce(new.started_at, now()); new.completed_at := now();
    end if;
  end if;

  -- after approval the request content is locked (like a signed paper form)
  if old.status in ('approved', 'in_progress', 'completed', 'rejected') then
    locked_keys := array['request_date','site_id','company_id','project_text','vehicle_id','equipment_text','plate_no','model',
                         'driver_id','driver_name','meter_reading','meter_unit','fault','fault_cause','site_notes',
                         'supervisor_name','approver_name','approval_notes','request_no'];
    if old.status in ('completed', 'rejected') then
      locked_keys := locked_keys || array['technician_opinion','last_change_date'];
    end if;
    o := to_jsonb(old); n := to_jsonb(new);
    foreach k in array locked_keys loop
      if (o -> k) is distinct from (n -> k) then
        raise exception 'MR_LOCKED: request % is % and its % cannot be changed; create a new request', old.request_no, old.status, k;
      end if;
    end loop;
  end if;
  if new.decided_at is distinct from old.decided_at and new.status = old.status then
    new.decided_at := old.decided_at; new.decided_by := old.decided_by;
  end if;
  return new;
end $$;

-- A km reading on a request raises the vehicle odometer (never lowers it).
create or replace function trg_mr_after() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.deleted_at is null and new.vehicle_id is not null and new.meter_unit = 'km' and new.meter_reading is not null then
    perform bump_odometer(new.vehicle_id, new.meter_reading, 'maintenance');
  end if;
  return new;
end $$;

drop trigger if exists mr_before on maintenance_requests;
drop trigger if exists mr_after on maintenance_requests;
drop trigger if exists set_updated_at on maintenance_requests;
drop trigger if exists block_delete on maintenance_requests;
drop trigger if exists audit on maintenance_requests;
create trigger mr_before before insert or update on maintenance_requests for each row execute function trg_mr_before();
create trigger mr_after after insert or update of meter_reading, vehicle_id on maintenance_requests for each row execute function trg_mr_after();
create trigger set_updated_at before update on maintenance_requests for each row execute function trg_set_updated_at();
create trigger block_delete before delete on maintenance_requests for each row execute function trg_block_delete();
create trigger audit after insert or update or delete on maintenance_requests for each row execute function trg_audit();

-- Security: same rules as the other operational tables.
alter table maintenance_requests enable row level security;
drop policy if exists p_select on maintenance_requests;
drop policy if exists p_insert on maintenance_requests;
drop policy if exists p_update on maintenance_requests;
create policy p_select on maintenance_requests for select to authenticated using (has_perm('view'));
create policy p_insert on maintenance_requests for insert to authenticated with check (has_perm('create'));
create policy p_update on maintenance_requests for update to authenticated using (has_perm('edit') or has_perm_text('approve_maintenance')) with check (has_perm('edit') or has_perm_text('approve_maintenance'));
revoke all on maintenance_requests from anon;
revoke delete, truncate, references, trigger on maintenance_requests from authenticated;
grant select, insert, update on maintenance_requests to authenticated;
revoke all on sequence maint_request_no_seq from anon;
grant usage on sequence maint_request_no_seq to authenticated;
revoke execute on function trg_mr_before(), trg_mr_after() from public, anon;

-- Attachments: fault photos, invoices and technical reports on a request.
alter table attachments drop constraint if exists attachments_entity_type_check;
alter table attachments add constraint attachments_entity_type_check check (entity_type in (
  'vehicle','employee','document','authorization','oil_change','maintenance',
  'accident','handover','housing_maintenance','food_supply','maintenance_request'));
alter table attachments drop constraint if exists attachments_category_check;
alter table attachments add constraint attachments_category_check check (category in (
  'oil_invoice','maintenance_invoice','repair_photo','accident_photo','accident_invoice',
  'handover_photo_before','handover_photo_after','handover_signed_form',
  'vehicle_photo','document_image','authorization_image',
  'housing_invoice','food_invoice','other','fault_photo','technical_report'));

-- Follow-ups / bell: requests not yet approved or not yet finished.
create or replace view v_followups with (security_invoker = true) as
select
  d.owner_type as subject_type, d.owner_id as subject_id, d.subject_label,
  d.doc_type as alert_type, d.status, d.site_id, d.company_id,
  d.expiry_date as due_date, d.days_left, null::int as km_left,
  case when d.status in ('expired','not_authorized','missing') then 1
       when d.status = 'expiring' and d.days_left <= 7 then 1
       when d.status = 'expiring' then 2 else 3 end as severity
from v_document_status d
where d.status in ('expired','expiring','no_date','missing','not_authorized')
union all
select 'vehicle', o.vehicle_id, v.code || U&' \2014 ' || v.plate_no, 'oil_change', o.status, v.site_id, s.company_id,
       null, null, o.remaining_km,
       case when o.status in ('due','overdue') then 1 else 2 end
from v_vehicle_oil_status o
join vehicles v on v.id = o.vehicle_id
left join sites s on s.id = v.site_id
where o.status in ('soon','due','overdue')
union all
select 'vehicle', a.vehicle_id, v.code || U&' \2014 ' || v.plate_no, 'accident', a.status::text, a.site_id, s.company_id,
       (a.occurred_at at time zone 'Asia/Riyadh')::date, app_today() - (a.occurred_at at time zone 'Asia/Riyadh')::date, null, 2
from accidents a
join vehicles v on v.id = a.vehicle_id
left join sites s on s.id = a.site_id
where a.deleted_at is null and a.status <> 'completed'
union all
select 'maintenance_request', r.id, r.request_no || U&' \2014 ' || coalesce(nullif(r.plate_no, ''), r.equipment_text, ''),
       'maintenance_request', r.status, r.site_id, r.company_id,
       r.request_date, app_today() - r.request_date, null,
       case when r.status in ('new','pending_supervisor') then 1 else 2 end
from maintenance_requests r
where r.deleted_at is null and r.status in ('new','pending_supervisor','approved','in_progress');
grant select on v_followups to authenticated;

select 'MAINTENANCE_REQUESTS_OK' as result;

-- =====================================================================
-- 0008: free-text company / site / people fields, registration data, oil payer text.
-- ASCII only. Adds columns only; no existing data is changed or removed. Safe to run more than once.
-- =====================================================================

alter table vehicles add column if not exists registration_type   text;  -- e.g. private, private transport
alter table vehicles add column if not exists registration_serial text;  -- serial number printed on the registration card
alter table vehicles add column if not exists current_user_name   text;  -- person using the vehicle now (free text)
alter table vehicles add column if not exists authorized_name     text;  -- person authorized to drive it (free text)
alter table vehicles add column if not exists location_text       text;  -- where the vehicle is now (free text)
alter table oil_changes add column if not exists payer_text       text;  -- who paid the invoice when it is not a registered company

-- Find a company by name, or register it (typed freely in a form). Needs create or edit permission.
create or replace function ensure_company(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')); cid uuid;
begin
  if n = '' then return null; end if;
  if not (has_perm('create') or has_perm('edit')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select id into cid from companies where lower(btrim(name)) = lower(n) limit 1;
  if cid is null then
    insert into companies(name) values (n) returning id into cid;
  end if;
  return cid;
end $$;

-- Find a site / project by name, or register it under the given company.
create or replace function ensure_site(p_name text, p_company uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')); sid uuid;
begin
  if n = '' then return null; end if;
  if not (has_perm('create') or has_perm('edit')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select id into sid from sites where lower(btrim(name)) = lower(n) limit 1;
  if sid is null then
    if p_company is null then raise exception 'SITE_COMPANY_REQUIRED: choose the company of the new site'; end if;
    insert into sites(name, company_id, kind) values (n, p_company, 'other') returning id into sid;
  end if;
  return sid;
end $$;
revoke execute on function ensure_company(text), ensure_site(text, uuid) from public, anon;
grant execute on function ensure_company(text), ensure_site(text, uuid) to authenticated;

-- Rebuild the vehicles overview so it includes the new vehicle columns (v.* is expanded when the view is created).
drop view if exists v_vehicles_overview;
create view v_vehicles_overview with (security_invoker = true) as
select
  v.*,
  oc.name  as owner_company_name,
  s.name   as site_name,
  s.company_id as site_company_id,
  sc.name  as site_company_name,
  e.full_name as driver_name,
  e.code      as driver_code,
  va.status   as authorization_status,
  va.expiry_date as authorization_expiry,
  oil.next_odometer as oil_next_odometer,
  oil.remaining_km  as oil_remaining_km,
  oil.status        as oil_status,
  nd.doc_type    as nearest_doc_type,
  nd.expiry_date as nearest_doc_expiry,
  nd.days_left   as nearest_doc_days_left
from vehicles v
join companies oc on oc.id = v.owner_company_id
left join sites s on s.id = v.site_id
left join companies sc on sc.id = s.company_id
left join employees e on e.id = v.current_driver_id
left join v_vehicle_authorization va on va.vehicle_id = v.id
left join v_vehicle_oil_status oil on oil.vehicle_id = v.id
left join lateral (
  select ds.doc_type, ds.expiry_date, ds.days_left from v_document_status ds
  where ds.owner_type = 'vehicle' and ds.owner_id = v.id and ds.expiry_date is not null
  order by ds.expiry_date limit 1
) nd on true
where v.deleted_at is null;
revoke all on v_vehicles_overview from anon;
revoke insert, update, delete, truncate, references, trigger on v_vehicles_overview from authenticated;
grant select on v_vehicles_overview to authenticated;

select 'FREE_TEXT_FIELDS_OK' as result;

-- =====================================================================
-- 0009: mobile number of the vehicle's current user (optional). ASCII only. Safe to run more than once.
-- Stored in international form +9665XXXXXXXX (the app converts 05..., 5..., 00966..., +966...).
-- =====================================================================
alter table vehicles add column if not exists current_user_mobile text;
alter table vehicles drop constraint if exists vehicles_user_mobile_format;
alter table vehicles add constraint vehicles_user_mobile_format
  check (current_user_mobile is null or current_user_mobile ~ '^\+9665[0-9]{8}$');

-- Rebuild the vehicles overview so it includes the new vehicle columns (v.* is expanded when the view is created).
drop view if exists v_vehicles_overview;
create view v_vehicles_overview with (security_invoker = true) as
select
  v.*,
  oc.name  as owner_company_name,
  s.name   as site_name,
  s.company_id as site_company_id,
  sc.name  as site_company_name,
  e.full_name as driver_name,
  e.code      as driver_code,
  va.status   as authorization_status,
  va.expiry_date as authorization_expiry,
  oil.next_odometer as oil_next_odometer,
  oil.remaining_km  as oil_remaining_km,
  oil.status        as oil_status,
  nd.doc_type    as nearest_doc_type,
  nd.expiry_date as nearest_doc_expiry,
  nd.days_left   as nearest_doc_days_left
from vehicles v
join companies oc on oc.id = v.owner_company_id
left join sites s on s.id = v.site_id
left join companies sc on sc.id = s.company_id
left join employees e on e.id = v.current_driver_id
left join v_vehicle_authorization va on va.vehicle_id = v.id
left join v_vehicle_oil_status oil on oil.vehicle_id = v.id
left join lateral (
  select ds.doc_type, ds.expiry_date, ds.days_left from v_document_status ds
  where ds.owner_type = 'vehicle' and ds.owner_id = v.id and ds.expiry_date is not null
  order by ds.expiry_date limit 1
) nd on true
where v.deleted_at is null;
revoke all on v_vehicles_overview from anon;
revoke insert, update, delete, truncate, references, trigger on v_vehicles_overview from authenticated;
grant select on v_vehicles_overview to authenticated;

select 'USER_MOBILE_OK' as result;

-- =====================================================================
-- 0010: new vehicle card (add / edit). ASCII only. Adds columns and one protected table only;
-- no existing vehicle, document, expense or history row is changed or removed. Safe to run more than once.
--  * wheels_count, operating state (inside / outside / other + free text), insurance expiry,
--    manual cost fields (oil, maintenance, maintenance total) on vehicles
--  * ID numbers of the current user and of the owner in vehicle_private: readable only with view_sensitive
-- =====================================================================
alter table vehicles add column if not exists wheels_count     int;
alter table vehicles add column if not exists op_state         text;
alter table vehicles add column if not exists op_state_text    text;
alter table vehicles add column if not exists insurance_expiry date;
alter table vehicles add column if not exists cost_oil         numeric(12,2);
alter table vehicles add column if not exists cost_maint       numeric(12,2);
alter table vehicles add column if not exists cost_maint_total numeric(12,2);

alter table vehicles drop constraint if exists vehicles_wheels_count_range;
alter table vehicles add constraint vehicles_wheels_count_range check (wheels_count is null or wheels_count between 1 and 40);
alter table vehicles drop constraint if exists vehicles_op_state_values;
alter table vehicles add constraint vehicles_op_state_values check (op_state is null or op_state in ('inside', 'outside', 'other'));
alter table vehicles drop constraint if exists vehicles_op_state_other_text;
alter table vehicles add constraint vehicles_op_state_other_text check (op_state is distinct from 'other' or nullif(btrim(op_state_text), '') is not null);
alter table vehicles drop constraint if exists vehicles_costs_positive;
alter table vehicles add constraint vehicles_costs_positive check (coalesce(cost_oil, 0) >= 0 and coalesce(cost_maint, 0) >= 0 and coalesce(cost_maint_total, 0) >= 0);

-- ID numbers (user / owner): separate table, same protection as employee_private
create table if not exists vehicle_private (
  vehicle_id         uuid primary key references vehicles(id),
  current_user_id_no text,
  owner_id_no        text,
  updated_at         timestamptz not null default now(),
  constraint vp_user_id_digits  check (current_user_id_no is null or current_user_id_no ~ '^[0-9]{1,20}$'),
  constraint vp_owner_id_digits check (owner_id_no is null or owner_id_no ~ '^[0-9]{1,20}$')
);
alter table vehicle_private enable row level security;
drop policy if exists p_select on vehicle_private;
drop policy if exists p_insert on vehicle_private;
drop policy if exists p_update on vehicle_private;
create policy p_select on vehicle_private for select to authenticated using (has_perm('view_sensitive'));
create policy p_insert on vehicle_private for insert to authenticated with check (has_perm('create') and has_perm('view_sensitive'));
create policy p_update on vehicle_private for update to authenticated
  using (has_perm('edit') and has_perm('view_sensitive')) with check (has_perm('edit') and has_perm('view_sensitive'));
revoke all on vehicle_private from anon, public;
revoke delete, truncate, references, trigger on vehicle_private from authenticated;
grant select, insert, update on vehicle_private to authenticated;

drop trigger if exists set_updated_at on vehicle_private;
create trigger set_updated_at before update on vehicle_private for each row execute function trg_set_updated_at();
drop trigger if exists block_delete on vehicle_private;
create trigger block_delete before delete on vehicle_private for each row execute function trg_block_delete();

-- audit without storing the numbers themselves
create or replace function trg_audit_vehicle_private() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into audit_log(table_name, record_id, action, changed_by, old_data, new_data, changes)
  values ('vehicle_private', coalesce(new.vehicle_id, old.vehicle_id)::text, tg_op, auth.uid(), null, null,
          '{"id_numbers": "(sensitive value changed)"}'::jsonb);
  return coalesce(new, old);
end $$;
revoke execute on function trg_audit_vehicle_private() from public, anon;
drop trigger if exists audit on vehicle_private;
create trigger audit after insert or update on vehicle_private for each row execute function trg_audit_vehicle_private();

-- Rebuild the vehicles overview so it includes the new vehicle columns (v.* is expanded when the view is created).
drop view if exists v_vehicles_overview;
create view v_vehicles_overview with (security_invoker = true) as
select
  v.*,
  oc.name  as owner_company_name,
  s.name   as site_name,
  s.company_id as site_company_id,
  sc.name  as site_company_name,
  e.full_name as driver_name,
  e.code      as driver_code,
  va.status   as authorization_status,
  va.expiry_date as authorization_expiry,
  oil.next_odometer as oil_next_odometer,
  oil.remaining_km  as oil_remaining_km,
  oil.status        as oil_status,
  nd.doc_type    as nearest_doc_type,
  nd.expiry_date as nearest_doc_expiry,
  nd.days_left   as nearest_doc_days_left
from vehicles v
join companies oc on oc.id = v.owner_company_id
left join sites s on s.id = v.site_id
left join companies sc on sc.id = s.company_id
left join employees e on e.id = v.current_driver_id
left join v_vehicle_authorization va on va.vehicle_id = v.id
left join v_vehicle_oil_status oil on oil.vehicle_id = v.id
left join lateral (
  select ds.doc_type, ds.expiry_date, ds.days_left from v_document_status ds
  where ds.owner_type = 'vehicle' and ds.owner_id = v.id and ds.expiry_date is not null
  order by ds.expiry_date limit 1
) nd on true
where v.deleted_at is null;
revoke all on v_vehicles_overview from anon;
revoke insert, update, delete, truncate, references, trigger on v_vehicles_overview from authenticated;
grant select on v_vehicles_overview to authenticated;

select 'VEHICLE_CARD_OK' as result;

-- =====================================================================
-- 0011: data protection before site updates.
--  * full backups kept inside the database (table system_backups), each verified with an md5 checksum
--  * download / upload of a backup file, integrity check before anything is restored
--  * restore in one transaction: "merge" (add missing records, keep current ones) or "full" (replace)
--  * automatic backup of the current state before every restore (undo), and an operation log
--  * field_migrations: old column -> new column mapping used when an old backup is restored into a newer version
--  * restore_leftovers: values from a backup that have no matching field anymore are kept here for review
-- Admin only. ASCII only. Adds tables/functions only; existing data is not changed. Safe to run more than once.
-- =====================================================================

create sequence if not exists backup_no_seq;

create table if not exists system_backups (
  id                uuid primary key default gen_random_uuid(),
  backup_no         text not null unique default ('BK-' || lpad(nextval('backup_no_seq')::text, 6, '0')),
  kind              text not null check (kind in ('manual', 'pre_update', 'pre_restore', 'uploaded')),
  note              text,
  created_at        timestamptz not null default now(),
  created_by        uuid,
  source_created_at timestamptz,
  app_version       text,
  schema_version    int not null default 0,
  counts            jsonb not null default '{}'::jsonb,
  checksum          text not null,
  size_bytes        bigint not null default 0,
  verified          boolean not null default false,
  payload           jsonb not null
);

create table if not exists system_backup_log (
  id         bigint generated always as identity primary key,
  at         timestamptz not null default now(),
  by_user    uuid,
  action     text not null,
  backup_id  uuid,
  backup_no  text,
  ok         boolean not null,
  details    jsonb
);

create table if not exists field_migrations (
  table_name text not null,
  old_column text not null,
  new_column text not null,
  note       text,
  primary key (table_name, old_column)
);

create table if not exists restore_leftovers (
  id           bigint generated always as identity primary key,
  restored_at  timestamptz not null default now(),
  backup_label text,
  table_name   text not null,
  record_id    text,
  data         jsonb not null,
  reviewed     boolean not null default false
);

-- admin can read; all writes go through the functions below
do $$
declare t text;
begin
  foreach t in array array['system_backups', 'system_backup_log', 'field_migrations', 'restore_leftovers'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists p_select on public.%I', t);
    execute format('create policy p_select on public.%I for select to authenticated using (is_admin())', t);
    execute format('revoke all on public.%I from anon, public', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on public.%I from authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
end $$;

insert into app_settings(key, value, description)
values ('system_id', to_jsonb(gen_random_uuid()::text), 'system identifier (backups)')
on conflict (key) do nothing;

create or replace function app_schema_version() returns int language sql immutable as $$ select 11 $$;

-- every table of the system, parents before children
create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches', 'audit_log']
$$;
-- accounts and permissions are saved in the backup but never overwritten by a restore (safety)
create or replace function restore_table_list() returns text[] language sql immutable as $$
  select array(select t from unnest(backup_table_list()) t where t not in ('profiles', 'user_permissions'))
$$;

create or replace function _backup_log(p_action text, p_id uuid, p_no text, p_ok boolean, p_details jsonb) returns void
language sql security definer set search_path = public as $$
  insert into system_backup_log(by_user, action, backup_id, backup_no, ok, details) values (auth.uid(), p_action, p_id, p_no, p_ok, p_details)
$$;

-- consistent snapshot of every table (one transaction). No passwords: auth.users is not included.
create or replace function _backup_snapshot() returns jsonb
language plpgsql security definer set search_path = public as $$
declare t text; rows jsonb; tbls jsonb := '{}'; cnt jsonb := '{}';
begin
  foreach t in array backup_table_list() loop
    if to_regclass('public.' || t) is null then continue; end if;
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x', t) into rows;
    tbls := tbls || jsonb_build_object(t, rows);
    cnt := cnt || jsonb_build_object(t, jsonb_array_length(rows));
  end loop;
  return jsonb_build_object('format', 'fleet-backup', 'version', 2, 'schema_version', app_schema_version(),
    'system_id', (select value #>> '{}' from app_settings where key = 'system_id'),
    'created_at', now(), 'counts', cnt, 'tables', tbls);
end $$;

create or replace function _create_backup(p_kind text, p_note text, p_app_version text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare pl jsonb; t text; n bigint; rec system_backups%rowtype;
begin
  pl := _backup_snapshot() || jsonb_build_object('app_version', p_app_version, 'kind', p_kind);
  -- verification 1: every table in the copy has exactly the rows that exist now
  foreach t in array backup_table_list() loop
    if to_regclass('public.' || t) is null then continue; end if;
    execute format('select count(*) from public.%I', t) into n;
    if n <> jsonb_array_length(pl->'tables'->t) then raise exception 'BACKUP_VERIFY_FAILED: %', t; end if;
  end loop;
  insert into system_backups(kind, note, created_by, source_created_at, app_version, schema_version, counts, checksum, size_bytes, verified, payload)
  values (p_kind, p_note, auth.uid(), now(), p_app_version, app_schema_version(), pl->'counts', md5(pl::text), octet_length(pl::text), false, pl)
  returning * into rec;
  -- verification 2: the stored copy reads back identical
  if (select md5(payload::text) from system_backups where id = rec.id) <> rec.checksum then raise exception 'BACKUP_VERIFY_FAILED: checksum'; end if;
  update system_backups set verified = true where id = rec.id;
  if p_kind <> 'pre_restore' then
    insert into app_settings(key, value, description)
    values ('last_backup', jsonb_build_object('at', rec.created_at, 'counts', rec.counts, 'backup_no', rec.backup_no), 'last backup')
    on conflict (key) do update set value = excluded.value;
  end if;
  perform _backup_log('create', rec.id, rec.backup_no, true, jsonb_build_object('kind', p_kind, 'size', rec.size_bytes));
  return jsonb_build_object('id', rec.id, 'backup_no', rec.backup_no, 'created_at', rec.created_at, 'kind', p_kind,
    'counts', rec.counts, 'checksum', rec.checksum, 'size_bytes', rec.size_bytes, 'verified', true);
end $$;

create or replace function create_backup(p_kind text default 'manual', p_note text default null, p_app_version text default null) returns jsonb
language plpgsql security definer set search_path = public set statement_timeout = '120s' as $$
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_kind not in ('manual', 'pre_update') then raise exception 'BACKUP_KIND_INVALID'; end if;
  return _create_backup(p_kind, p_note, p_app_version);
end $$;

-- the exact stored text of a backup (numbers keep their digits), for download
create or replace function backup_download(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public set statement_timeout = '120s' as $$
declare r system_backups%rowtype;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from system_backups where id = p_id;
  if not found then raise exception 'BACKUP_NOT_FOUND'; end if;
  if md5(r.payload::text) <> r.checksum then raise exception 'BACKUP_CORRUPT'; end if;
  perform _backup_log('download', r.id, r.backup_no, true, null);
  return jsonb_build_object('backup_no', r.backup_no, 'checksum', r.checksum, 'created_at', coalesce(r.source_created_at, r.created_at), 'text', r.payload::text);
end $$;

-- a backup file chosen on the device: {"integrity": {"md5": ...}, "backup": {...}} or an older plain backup
create or replace function import_backup(p_text text, p_file_name text default null) returns jsonb
language plpgsql security definer set search_path = public set statement_timeout = '120s' as $$
declare doc jsonb; body jsonb; integ jsonb; cnt jsonb; rec system_backups%rowtype; sid text;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  begin doc := p_text::jsonb; exception when others then raise exception 'BACKUP_INVALID: not a JSON file'; end;
  if doc ? 'backup' then body := doc->'backup'; integ := doc->'integrity'; else body := doc; integ := null; end if;
  if jsonb_typeof(body) <> 'object' or body->>'format' is distinct from 'fleet-backup' or jsonb_typeof(body->'tables') is distinct from 'object' then
    raise exception 'BACKUP_INVALID: not a backup of this system';
  end if;
  if integ is not null and integ->>'md5' is distinct from md5(body::text) then raise exception 'BACKUP_CORRUPT: checksum does not match'; end if;
  if exists (select 1 from jsonb_each(body->'tables') e where jsonb_typeof(e.value) <> 'array') then raise exception 'BACKUP_INVALID: table is not a list'; end if;
  if exists (select 1 from jsonb_each(body->'tables') e, jsonb_array_elements(e.value) x where jsonb_typeof(x) <> 'object') then raise exception 'BACKUP_INVALID: bad record'; end if;
  if body ? 'counts' and exists (select 1 from jsonb_each(body->'counts') c
       where jsonb_array_length(coalesce(body->'tables'->c.key, '[]'::jsonb)) <> (c.value #>> '{}')::int) then
    raise exception 'BACKUP_CORRUPT: record counts do not match';
  end if;
  if not exists (select 1 from jsonb_object_keys(body->'tables') k where k in ('vehicles', 'companies')) then raise exception 'BACKUP_INVALID: no vehicles or companies'; end if;
  select jsonb_object_agg(e.key, jsonb_array_length(e.value)) into cnt from jsonb_each(body->'tables') e;
  sid := (select value #>> '{}' from app_settings where key = 'system_id');
  insert into system_backups(kind, note, created_by, source_created_at, app_version, schema_version, counts, checksum, size_bytes, verified, payload)
  values ('uploaded', p_file_name, auth.uid(), nullif(body->>'created_at', '')::timestamptz, body->>'app_version',
          coalesce((body->>'schema_version')::int, 0), cnt, md5(body::text), octet_length(body::text), true, body)
  returning * into rec;
  perform _backup_log('upload', rec.id, rec.backup_no, true, jsonb_build_object('file', p_file_name, 'integrity_checked', integ is not null));
  return jsonb_build_object('id', rec.id, 'backup_no', rec.backup_no, 'counts', cnt, 'integrity_checked', integ is not null,
    'same_system', (body->>'system_id') is null or body->>'system_id' = sid);
end $$;

create or replace function _rec_label(p_table text, r jsonb) returns text language sql immutable as $$
  select coalesce(nullif(concat_ws(' - ',
           coalesce(r->>'code', r->>'oil_no', r->>'maint_no', r->>'accident_no', r->>'form_no', r->>'op_no', r->>'request_no'),
           coalesce(r->>'plate_no', r->>'full_name', r->>'name', r->>'key', r->>'file_name', r->>'doc_type')), ''), r->>'id')
$$;

-- the restore itself (one transaction, called by restore_backup / check_backup)
create or replace function _restore_core(p_payload jsonb, p_mode text, p_label text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  tabs text[] := restore_table_list();
  t text; i int; rows jsonb; m record; cols text[]; allcols text[]; idcols text[]; present text[]; pk text;
  n_total int; n_exist int; n_ins int; n_left int; n_removed int; slow boolean;
  collist text; sel text; ovr text; r jsonb; one int; extra jsonb; mx bigint; cur bigint; seqname text;
  rep jsonb := '{}'; conflicts jsonb := '[]'; failed jsonb := '[]';
  tot_ins int := 0; tot_keep int := 0; tot_left int := 0; tot_removed int := 0; tot_backup int := 0;
begin
  if p_mode not in ('merge', 'full') then raise exception 'RESTORE_MODE_INVALID'; end if;
  foreach t in array tabs loop
    if to_regclass('public.' || t) is not null then execute format('alter table public.%I disable trigger user', t); end if;
  end loop;
  if p_mode = 'full' then
    for i in reverse array_length(tabs, 1)..1 loop
      t := tabs[i];
      if to_regclass('public.' || t) is null or t = 'audit_log' then continue; end if;   -- the audit log is never deleted
      select a.attname into pk from pg_index x join pg_attribute a on a.attrelid = x.indrelid and a.attnum = any(x.indkey)
        where x.indrelid = ('public.' || t)::regclass and x.indisprimary limit 1;
      rows := coalesce(p_payload->'tables'->t, '[]'::jsonb);
      execute format('select count(*) from public.%I y where y.%I::text not in (select x->>%L from jsonb_array_elements($1) x where x ? %L)', t, pk, pk, pk)
        using rows into n_removed;
      if t = 'app_settings' then
        select count(*) into n_removed from app_settings y where y.key not in ('system_id', 'last_backup')
          and y.key not in (select x->>'key' from jsonb_array_elements(rows) x);
        delete from app_settings where key not in ('system_id', 'last_backup');
      else execute format('delete from public.%I', t); end if;
      rep := rep || jsonb_build_object(t, jsonb_build_object('removed_not_in_backup', n_removed));
      tot_removed := tot_removed + n_removed;
    end loop;
  end if;

  foreach t in array tabs loop
    if to_regclass('public.' || t) is null then continue; end if;
    rows := p_payload->'tables'->t;
    if rows is null or jsonb_typeof(rows) <> 'array' then
      rep := jsonb_set(rep, array[t], coalesce(rep->t, '{}') || '{"missing_in_backup": true}'); continue;
    end if;
    -- old field names -> new field names
    for m in select old_column, new_column from field_migrations where table_name = t loop
      select coalesce(jsonb_agg(case when x ? m.old_column and not x ? m.new_column
                                     then (x - m.old_column) || jsonb_build_object(m.new_column, x->m.old_column) else x end), '[]')
        into rows from jsonb_array_elements(rows) x;
    end loop;
    select array_agg(a.attname::text order by a.attnum), array_agg(a.attname::text) filter (where a.attidentity <> '')
      into cols, idcols
      from pg_attribute a where a.attrelid = ('public.' || t)::regclass and a.attnum > 0 and not a.attisdropped and a.attgenerated = '';
    select array_agg(a.attname::text) into allcols from pg_attribute a where a.attrelid = ('public.' || t)::regclass and a.attnum > 0 and not a.attisdropped;
    select a.attname into pk from pg_index x join pg_attribute a on a.attrelid = x.indrelid and a.attnum = any(x.indkey)
      where x.indrelid = ('public.' || t)::regclass and x.indisprimary limit 1;
    select coalesce(array_agg(distinct k), '{}') into present from jsonb_array_elements(rows) x, jsonb_object_keys(x) k where k = any(cols);
    n_total := jsonb_array_length(rows);
    tot_backup := tot_backup + n_total;
    if n_total = 0 or not (pk = any(present)) then
      rep := jsonb_set(rep, array[t], coalesce(rep->t, '{}') || jsonb_build_object('in_backup', n_total, 'restored', 0, 'kept_existing', 0));
      continue;
    end if;
    -- information without a matching field anymore: kept for review, never dropped
    insert into restore_leftovers(backup_label, table_name, record_id, data)
      select p_label, t, x->>pk, e.extra from jsonb_array_elements(rows) x
      cross join lateral (select jsonb_object_agg(j.key, j.value) as extra from jsonb_each(x) j where j.key <> all(allcols) and j.value <> 'null'::jsonb) e
      where e.extra is not null;
    get diagnostics n_left = row_count;
    execute format('select count(*) from jsonb_array_elements($1) x where exists (select 1 from public.%I y where y.%I::text = x->>%L)', t, pk, pk)
      using rows into n_exist;
    collist := (select string_agg(format('%I', c), ', ') from unnest(present) c);
    sel := (select string_agg(format('s.%I', c), ', ') from unnest(present) c);
    ovr := case when present && coalesce(idcols, '{}') then 'overriding system value' else '' end;
    slow := false;
    begin
      execute format('with s0 as (select * from jsonb_populate_recordset(null::public.%1$I, $1)), '
                     'ins as (insert into public.%1$I (%2$s) %3$s select %4$s from s0 s where not exists (select 1 from public.%1$I y where y.%5$I = s.%5$I) on conflict do nothing returning 1) '
                     'select count(*) from ins', t, collist, ovr, sel, pk) using rows into n_ins;
    exception when others then
      slow := true; n_ins := 0;
      -- row by row: tells exactly which record failed and why (the others are restored)
      for r in select x from jsonb_array_elements(rows) x loop
        execute format('select count(*) from public.%I y where y.%I::text = $1', t, pk) using r->>pk into one;
        continue when one > 0;
        begin
          execute format('insert into public.%1$I (%2$s) %3$s select %4$s from jsonb_populate_record(null::public.%1$I, $1) s', t, collist, ovr, sel) using r;
          n_ins := n_ins + 1;
        exception when unique_violation then
          conflicts := conflicts || jsonb_build_object('table', t, 'id', r->>pk, 'label', _rec_label(t, r), 'reason', 'unique', 'detail', sqlerrm);
        when others then
          failed := failed || jsonb_build_object('table', t, 'id', r->>pk, 'label', _rec_label(t, r), 'reason', sqlstate, 'detail', sqlerrm);
        end;
      end loop;
    end;
    if not slow and n_total - n_exist - n_ins > 0 then
      -- not inserted and not present: another record already uses the same unique value (plate, VIN, number...)
      execute format('select coalesce(jsonb_agg(jsonb_build_object(''table'', %L, ''id'', x->>%L, ''label'', _rec_label(%L, x), ''reason'', ''unique'')), ''[]'') '
                     'from jsonb_array_elements($1) x where not exists (select 1 from public.%I y where y.%I::text = x->>%L)', t, pk, t, t, pk, pk)
        using rows into extra;
      conflicts := conflicts || extra;
    end if;
    rep := jsonb_set(rep, array[t], coalesce(rep->t, '{}') || jsonb_build_object('in_backup', n_total, 'restored', n_ins, 'kept_existing', n_exist, 'leftovers', n_left));
    tot_ins := tot_ins + n_ins; tot_keep := tot_keep + n_exist; tot_left := tot_left + n_left;
  end loop;

  -- numbering continues after the highest restored number (never goes back)
  for seqname, t, pk in select * from (values ('employee_code_seq', 'employees', 'code'), ('vehicle_code_seq', 'vehicles', 'code'), ('oil_no_seq', 'oil_changes', 'oil_no'),
      ('maint_no_seq', 'maintenance', 'maint_no'), ('accident_no_seq', 'accidents', 'accident_no'), ('handover_no_seq', 'handovers', 'form_no'),
      ('housing_no_seq', 'housing_maintenance', 'op_no'), ('food_no_seq', 'food_supplies', 'op_no'), ('maint_request_no_seq', 'maintenance_requests', 'request_no')) v(a, b, c) loop
    if to_regclass('public.' || seqname) is null or to_regclass('public.' || t) is null then continue; end if;
    execute format('select coalesce(max(nullif(regexp_replace(%I, ''\D'', '''', ''g''), '''')::bigint), 0) from public.%I', pk, t) into mx;
    execute format('select last_value from public.%I', seqname) into cur;
    if mx > cur then perform setval('public.' || seqname, mx); end if;
  end loop;
  foreach t in array array['site_history', 'odometer_readings', 'vehicle_field_history', 'audit_log'] loop
    seqname := pg_get_serial_sequence('public.' || t, 'id');
    if seqname is null then continue; end if;
    execute format('select coalesce(max(id), 0) from public.%I', t) into mx;
    execute format('select last_value from %s', seqname) into cur;
    if mx > cur then perform setval(seqname, mx); end if;
  end loop;

  foreach t in array tabs loop
    if to_regclass('public.' || t) is not null then execute format('alter table public.%I enable trigger user', t); end if;
  end loop;
  return jsonb_build_object('mode', p_mode, 'tables', rep, 'in_backup', tot_backup, 'restored', tot_ins, 'kept_existing', tot_keep,
    'removed_not_in_backup', tot_removed, 'leftovers', tot_left,
    'conflicts_count', jsonb_array_length(conflicts), 'conflicts', (select coalesce(jsonb_agg(x), '[]') from (select x from jsonb_array_elements(conflicts) x limit 300) s),
    'failed_count', jsonb_array_length(failed), 'failed', (select coalesce(jsonb_agg(x), '[]') from (select x from jsonb_array_elements(failed) x limit 300) s),
    'accounts', 'unchanged');
end $$;

-- "check the backup": integrity + structure + a full trial run of both modes that is rolled back (nothing changes)
create or replace function check_backup(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public set statement_timeout = '120s' as $$
declare r system_backups%rowtype; problems jsonb := '[]'; merge_rep jsonb; full_rep jsonb; sid text;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from system_backups where id = p_id;
  if not found then raise exception 'BACKUP_NOT_FOUND'; end if;
  if md5(r.payload::text) <> r.checksum then
    perform _backup_log('check', r.id, r.backup_no, false, jsonb_build_object('error', 'checksum'));
    return jsonb_build_object('ok', false, 'backup_no', r.backup_no, 'problems', jsonb_build_array('checksum'));
  end if;
  if r.payload->>'format' is distinct from 'fleet-backup' or jsonb_typeof(r.payload->'tables') is distinct from 'object' then problems := problems || '["format"]'; end if;
  if r.schema_version > app_schema_version() then problems := problems || '["newer_schema"]'; end if;
  sid := (select value #>> '{}' from app_settings where key = 'system_id');
  begin
    merge_rep := _restore_core(r.payload, 'merge', r.backup_no || ' (check)');
    raise exception 'DRY_RUN_DONE';
  exception when others then
    if sqlerrm <> 'DRY_RUN_DONE' then merge_rep := jsonb_build_object('error', sqlerrm); problems := problems || '["merge_error"]'; end if;
  end;
  begin
    full_rep := _restore_core(r.payload, 'full', r.backup_no || ' (check)');
    raise exception 'DRY_RUN_DONE';
  exception when others then
    if sqlerrm <> 'DRY_RUN_DONE' then full_rep := jsonb_build_object('error', sqlerrm); problems := problems || '["full_error"]'; end if;
  end;
  perform _backup_log('check', r.id, r.backup_no, jsonb_array_length(problems) = 0, jsonb_build_object('problems', problems));
  return jsonb_build_object('ok', jsonb_array_length(problems) = 0, 'problems', problems, 'id', r.id, 'backup_no', r.backup_no, 'kind', r.kind,
    'created_at', coalesce(r.source_created_at, r.created_at), 'schema_version', r.schema_version, 'current_schema_version', app_schema_version(),
    'same_system', (r.payload->>'system_id') is null or r.payload->>'system_id' = sid, 'counts', r.counts, 'size_bytes', r.size_bytes,
    'merge', merge_rep, 'full', full_rep);
end $$;

-- the restore: integrity check, automatic backup of the current state, then everything in one transaction.
-- if anything unexpected fails, every change is undone and the current data stays as it was.
create or replace function restore_backup(p_id uuid, p_mode text, p_confirm text default null) returns jsonb
language plpgsql security definer set search_path = public set statement_timeout = '120s' as $$
declare r system_backups%rowtype; pre jsonb; rep jsonb;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_mode not in ('merge', 'full') then raise exception 'RESTORE_MODE_INVALID'; end if;
  if p_mode = 'full' and p_confirm is distinct from 'REPLACE' then raise exception 'RESTORE_CONFIRMATION_REQUIRED'; end if;
  select * into r from system_backups where id = p_id;
  if not found then raise exception 'BACKUP_NOT_FOUND'; end if;
  if md5(r.payload::text) <> r.checksum or r.payload->>'format' is distinct from 'fleet-backup' then
    perform _backup_log('restore_' || p_mode, r.id, r.backup_no, false, jsonb_build_object('error', 'BACKUP_CORRUPT'));
    return jsonb_build_object('ok', false, 'error', 'BACKUP_CORRUPT', 'backup_no', r.backup_no);
  end if;
  pre := _create_backup('pre_restore', 'auto before restoring ' || r.backup_no, null);
  begin
    rep := _restore_core(r.payload, p_mode, r.backup_no);
  exception when others then
    perform _backup_log('restore_' || p_mode, r.id, r.backup_no, false, jsonb_build_object('error', sqlerrm, 'pre_restore', pre->>'backup_no'));
    return jsonb_build_object('ok', false, 'error', sqlerrm, 'backup_no', r.backup_no, 'pre_restore', pre);
  end;
  perform _backup_log('restore_' || p_mode, r.id, r.backup_no, true, jsonb_build_object('restored', rep->'restored', 'kept', rep->'kept_existing',
    'conflicts', rep->'conflicts_count', 'failed', rep->'failed_count', 'pre_restore', pre->>'backup_no'));
  return rep || jsonb_build_object('ok', true, 'backup_no', r.backup_no, 'pre_restore', pre);
end $$;

-- leftovers reviewed
create or replace function mark_leftovers_reviewed(p_ids bigint[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  update restore_leftovers set reviewed = true where id = any(p_ids);
  get diagnostics n = row_count; return n;
end $$;

-- permissions: the public functions are for signed-in users (they check admin themselves); internals are not callable
do $$
declare f text;
begin
  foreach f in array array['app_schema_version()', 'backup_table_list()', 'restore_table_list()', '_backup_log(text, uuid, text, boolean, jsonb)',
      '_backup_snapshot()', '_create_backup(text, text, text)', '_rec_label(text, jsonb)', '_restore_core(jsonb, text, text)',
      'create_backup(text, text, text)', 'backup_download(uuid)', 'import_backup(text, text)', 'check_backup(uuid)',
      'restore_backup(uuid, text, text)', 'mark_leftovers_reviewed(bigint[])'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
  end loop;
  foreach f in array array['_backup_log(text, uuid, text, boolean, jsonb)', '_backup_snapshot()', '_create_backup(text, text, text)', '_restore_core(jsonb, text, text)'] loop
    execute format('revoke execute on function public.%s from authenticated', f);
  end loop;
  foreach f in array array['create_backup(text, text, text)', 'backup_download(uuid)', 'import_backup(text, text)', 'check_backup(uuid)',
      'restore_backup(uuid, text, text)', 'mark_leftovers_reviewed(bigint[])', 'app_schema_version()'] loop
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

select 'DATA_PROTECTION_OK' as result;

-- =====================================================================
-- 0012: vehicle insurance in the documents and alerts.
-- The insurance expiry date (vehicles.insurance_expiry, added in 0010) now appears in v_document_status,
-- so it shows in the documents page, the bell, the dashboard tasks, the reports and the nearest-document column.
-- Insurance status: valid / expiring (30 days or less) / expired; alert levels 30, 15, 7 and 1 day(s).
-- Only the view is replaced (same columns); no table or data is changed. ASCII only. Safe to run more than once.
-- =====================================================================
alter table vehicles add column if not exists insurance_expiry date;

create or replace view v_document_status with (security_invoker = true) as
with req as (
  -- documents every vehicle needs
  select 'vehicle'::text as owner_type, v.id as owner_id, t.dt::text as doc_type,
         v.code || U&' \2014 ' || v.plate_no as subject_label, v.site_id, s.company_id, v.owner_company_id
  from vehicles v
  left join sites s on s.id = v.site_id
  cross join (values ('registration'), ('periodic_inspection')) t(dt)
  where v.deleted_at is null
  union all
  -- iqama for every active employee; licence for current drivers or anyone with a recorded licence
  select 'employee', e.id, t.dt, e.full_name || ' (' || e.code || ')', e.site_id, e.company_id, null
  from employees e
  cross join (values ('iqama'), ('driving_license')) t(dt)
  where e.deleted_at is null and e.status <> 'terminated'
    and (t.dt = 'iqama'
         or exists (select 1 from vehicles v where v.current_driver_id = e.id and v.deleted_at is null)
         or exists (select 1 from documents d where d.employee_id = e.id and d.doc_type = 'driving_license' and d.deleted_at is null))
),
docs as (
  select r.*, d.id as record_id, d.doc_no, d.issue_date, d.expiry_date, null::boolean as is_authorized
  from req r
  left join lateral (
    select * from documents d
    where d.doc_type::text = r.doc_type and d.deleted_at is null
      and ((r.owner_type = 'vehicle' and d.vehicle_id = r.owner_id) or (r.owner_type = 'employee' and d.employee_id = r.owner_id))
    order by d.expiry_date desc nulls last, d.created_at desc limit 1
  ) d on true
  union all
  -- authorization of the current driver
  select 'vehicle', v.id, 'authorization', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         va.authorization_id, va.auth_no, va.issue_date, va.expiry_date, va.is_authorized
  from vehicles v
  join v_vehicle_authorization va on va.vehicle_id = v.id
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.current_driver_id is not null
  union all
  -- vehicle insurance (when a date was entered)
  select 'vehicle', v.id, 'insurance', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         v.id, null::text, null::date, v.insurance_expiry, null::boolean
  from vehicles v
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.insurance_expiry is not null
)
select
  owner_type, owner_id, doc_type, subject_label, site_id, company_id, owner_company_id,
  record_id, doc_no, issue_date, expiry_date,
  expiry_date - app_today() as days_left,
  case
    when record_id is null                          then 'missing'
    when is_authorized = false                      then 'not_authorized'
    when expiry_date is null                        then 'no_date'
    when expiry_date < app_today()                  then 'expired'
    when expiry_date - app_today() <= (case when doc_type = 'insurance' then 30 else (doc_alert_days())[1] end) then 'expiring'
    else 'valid'
  end as status,
  -- alert level: the smallest period that includes the days left (insurance: 30 / 15 / 7 / 1)
  (select min(x) from unnest(case when doc_type = 'insurance' then array[30, 15, 7, 1] else doc_alert_days() end) x
    where expiry_date is not null and expiry_date >= app_today() and expiry_date - app_today() <= x) as alert_level
from docs;

revoke all on v_document_status from anon;
revoke insert, update, delete, truncate, references, trigger on v_document_status from authenticated;
grant select on v_document_status to authenticated;

select 'INSURANCE_ALERTS_OK' as result;

-- =====================================================================
-- 0013: vehicle data management.
--  * extra fields defined in the settings (values in vehicles.custom_fields; definitions in app_settings)
--  * "delete card to the log": the vehicle is archived (never deleted) with who / when / why; its alerts stop
--  * archived vehicles log + restore of the same card (same ID, all records)
--  * full change history per vehicle (from the audit log) with an optional reason per edit
-- Adds columns / views / functions only; no data is changed or removed. ASCII only. Safe to run more than once.
-- =====================================================================
alter table vehicles add column if not exists custom_fields jsonb not null default '{}'::jsonb;
alter table vehicles add column if not exists deleted_by    uuid;
alter table vehicles add column if not exists delete_reason text;
alter table vehicles add column if not exists restored_at   timestamptz;
alter table vehicles add column if not exists restored_by   uuid;
alter table vehicles add column if not exists change_note   text;   -- optional reason written with an edit (kept in the history)

-- name of a user for history lists (profiles are otherwise only visible to admins)
create or replace function user_display_name(p uuid) returns text
language sql stable security definer set search_path = public as $$
  select case when p is null then null else coalesce((select coalesce(nullif(full_name, ''), email) from profiles where user_id = p), 'user') end
$$;
revoke execute on function user_display_name(uuid) from public, anon;
grant execute on function user_display_name(uuid) to authenticated;

-- vehicles overview again (v.* now includes the new columns)
drop view if exists v_vehicles_overview;
create view v_vehicles_overview with (security_invoker = true) as
select
  v.*,
  oc.name  as owner_company_name,
  s.name   as site_name,
  s.company_id as site_company_id,
  sc.name  as site_company_name,
  e.full_name as driver_name,
  e.code      as driver_code,
  va.status   as authorization_status,
  va.expiry_date as authorization_expiry,
  oil.next_odometer as oil_next_odometer,
  oil.remaining_km  as oil_remaining_km,
  oil.status        as oil_status,
  nd.doc_type    as nearest_doc_type,
  nd.expiry_date as nearest_doc_expiry,
  nd.days_left   as nearest_doc_days_left
from vehicles v
join companies oc on oc.id = v.owner_company_id
left join sites s on s.id = v.site_id
left join companies sc on sc.id = s.company_id
left join employees e on e.id = v.current_driver_id
left join v_vehicle_authorization va on va.vehicle_id = v.id
left join v_vehicle_oil_status oil on oil.vehicle_id = v.id
left join lateral (
  select ds.doc_type, ds.expiry_date, ds.days_left from v_document_status ds
  where ds.owner_type = 'vehicle' and ds.owner_id = v.id and ds.expiry_date is not null
  order by ds.expiry_date limit 1
) nd on true
where v.deleted_at is null;

revoke all on v_vehicles_overview from anon;
revoke insert, update, delete, truncate, references, trigger on v_vehicles_overview from authenticated;
grant select on v_vehicles_overview to authenticated;

-- every vehicle, active or archived (archived log, opening an archived card)
drop view if exists v_vehicles_archive;
create view v_vehicles_archive with (security_invoker = true) as
select
  v.*,
  user_display_name(v.deleted_by) as deleted_by_name,
  user_display_name(v.restored_by) as restored_by_name,
  oc.name  as owner_company_name,
  s.name   as site_name,
  s.company_id as site_company_id,
  sc.name  as site_company_name,
  e.full_name as driver_name,
  e.code      as driver_code,
  va.status   as authorization_status,
  va.expiry_date as authorization_expiry,
  oil.next_odometer as oil_next_odometer,
  oil.remaining_km  as oil_remaining_km,
  oil.status        as oil_status,
  nd.doc_type    as nearest_doc_type,
  nd.expiry_date as nearest_doc_expiry,
  nd.days_left   as nearest_doc_days_left
from vehicles v
join companies oc on oc.id = v.owner_company_id
left join sites s on s.id = v.site_id
left join companies sc on sc.id = s.company_id
left join employees e on e.id = v.current_driver_id
left join v_vehicle_authorization va on va.vehicle_id = v.id
left join v_vehicle_oil_status oil on oil.vehicle_id = v.id
left join lateral (
  select ds.doc_type, ds.expiry_date, ds.days_left from v_document_status ds
  where ds.owner_type = 'vehicle' and ds.owner_id = v.id and ds.expiry_date is not null
  order by ds.expiry_date limit 1
) nd on true
;

revoke all on v_vehicles_archive from anon;
revoke insert, update, delete, truncate, references, trigger on v_vehicles_archive from authenticated;
grant select on v_vehicles_archive to authenticated;

-- alerts stop for archived vehicles (documents, insurance and oil already skip them; now accidents and requests too)
create or replace view v_followups with (security_invoker = true) as
select
  d.owner_type as subject_type, d.owner_id as subject_id, d.subject_label,
  d.doc_type as alert_type, d.status, d.site_id, d.company_id,
  d.expiry_date as due_date, d.days_left, null::int as km_left,
  case when d.status in ('expired','not_authorized','missing') then 1
       when d.status = 'expiring' and d.days_left <= 7 then 1
       when d.status = 'expiring' then 2 else 3 end as severity
from v_document_status d
where d.status in ('expired','expiring','no_date','missing','not_authorized')
union all
select 'vehicle', o.vehicle_id, v.code || U&' \2014 ' || v.plate_no, 'oil_change', o.status, v.site_id, s.company_id,
       null, null, o.remaining_km,
       case when o.status in ('due','overdue') then 1 else 2 end
from v_vehicle_oil_status o
join vehicles v on v.id = o.vehicle_id
left join sites s on s.id = v.site_id
where o.status in ('soon','due','overdue')
union all
select 'vehicle', a.vehicle_id, v.code || U&' \2014 ' || v.plate_no, 'accident', a.status::text, a.site_id, s.company_id,
       (a.occurred_at at time zone 'Asia/Riyadh')::date, app_today() - (a.occurred_at at time zone 'Asia/Riyadh')::date, null, 2
from accidents a
join vehicles v on v.id = a.vehicle_id
left join sites s on s.id = a.site_id
where a.deleted_at is null and v.deleted_at is null and a.status <> 'completed'
union all
select 'maintenance_request', r.id, r.request_no || U&' \2014 ' || coalesce(nullif(r.plate_no, ''), r.equipment_text, ''),
       'maintenance_request', r.status, r.site_id, r.company_id,
       r.request_date, app_today() - r.request_date, null,
       case when r.status in ('new','pending_supervisor') then 1 else 2 end
from maintenance_requests r
where r.deleted_at is null and r.status in ('new','pending_supervisor','approved','in_progress')
  and (r.vehicle_id is null or exists (select 1 from vehicles vv where vv.id = r.vehicle_id and vv.deleted_at is null));
grant select on v_followups to authenticated;

-- move a card to the archived log (nothing is deleted)
create or replace function archive_vehicle(p_id uuid, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r vehicles%rowtype;
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from vehicles where id = p_id for update;
  if not found then raise exception 'VEHICLE_NOT_FOUND'; end if;
  if r.deleted_at is not null then raise exception 'VEHICLE_ALREADY_ARCHIVED'; end if;
  update vehicles set deleted_at = now(), deleted_by = auth.uid(), delete_reason = nullif(btrim(coalesce(p_reason, '')), ''),
         change_note = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'card moved to the archived log')
   where id = p_id returning * into r;
  return jsonb_build_object('id', r.id, 'code', r.code, 'deleted_at', r.deleted_at);
end $$;

-- bring the same card back (same ID, all its records)
create or replace function restore_vehicle(p_id uuid, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r vehicles%rowtype;
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from vehicles where id = p_id for update;
  if not found then raise exception 'VEHICLE_NOT_FOUND'; end if;
  if r.deleted_at is null then raise exception 'VEHICLE_NOT_ARCHIVED'; end if;
  if exists (select 1 from vehicles v where v.id <> p_id and v.deleted_at is null and v.plate_no = r.plate_no) then
    raise exception 'RESTORE_PLATE_CONFLICT: another active vehicle uses plate %', r.plate_no;
  end if;
  if r.vin is not null and exists (select 1 from vehicles v where v.id <> p_id and v.deleted_at is null and v.vin = r.vin) then
    raise exception 'RESTORE_VIN_CONFLICT: another active vehicle uses VIN %', r.vin;
  end if;
  update vehicles set deleted_at = null, restored_at = now(), restored_by = auth.uid(),
         change_note = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'card restored from the archived log')
   where id = p_id returning * into r;
  return jsonb_build_object('id', r.id, 'code', r.code, 'restored_at', r.restored_at);
end $$;

-- the complete change history of one vehicle (card, protected IDs, its documents), newest first.
-- sensitive values are never returned (vehicle_private is logged without numbers).
create or replace function vehicle_history(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not has_perm('view') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'table', a.table_name, 'action', a.action, 'at', a.changed_at,
             'by', user_display_name(a.changed_by), 'changes', a.changes, 'old', a.old_data, 'new', a.new_data) order by a.changed_at desc, a.id desc)
    from audit_log a
    where (a.table_name in ('vehicles', 'vehicle_private') and a.record_id = p_id::text)
       or (a.table_name = 'documents' and (a.old_data->>'vehicle_id' = p_id::text or a.new_data->>'vehicle_id' = p_id::text))
  ), '[]'::jsonb);
end $$;

revoke execute on function archive_vehicle(uuid, text), restore_vehicle(uuid, text), vehicle_history(uuid) from public, anon;
grant execute on function archive_vehicle(uuid, text), restore_vehicle(uuid, text), vehicle_history(uuid) to authenticated;

insert into app_settings(key, value, description)
values ('vehicle_fields_config', '{"labels": {}, "options": {}, "custom": []}'::jsonb, 'vehicle card: field names, lists and extra fields')
on conflict (key) do nothing;

select 'VEHICLE_MANAGEMENT_OK' as result;

-- 0014 keep-alive: a daily automatic visit (GitHub Actions) so the free Supabase project is never paused for inactivity.
-- keepalive() reads no table and returns only the word 'ok'. It is the ONLY public function a signed-out visitor may call.
create or replace function public.keepalive() returns text
language sql stable set search_path = public as $$ select 'ok'::text $$;

revoke execute on function public.keepalive() from public;
grant execute on function public.keepalive() to anon, authenticated;

select 'KEEPALIVE_OK' as result;

-- =====================================================================
-- 0015: Deleting a maintenance request moves it to an archived log (nothing is ever removed).
-- The request keeps its number, content, attachments, linked invoice and full audit history,
-- disappears from lists, alerts and reports, and can be restored as it was.
-- ASCII only. Safe to run more than once. Adds columns and functions only; no data is changed.
-- =====================================================================

alter table maintenance_requests add column if not exists deleted_by    uuid;
alter table maintenance_requests add column if not exists delete_reason text;
alter table maintenance_requests add column if not exists restored_at   timestamptz;
alter table maintenance_requests add column if not exists restored_by   uuid;
alter table maintenance_requests add column if not exists restore_note  text;

-- move a request to the archived log
create or replace function archive_request(p_id uuid, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r maintenance_requests%rowtype;
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from maintenance_requests where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if r.deleted_at is not null then raise exception 'REQUEST_ALREADY_ARCHIVED'; end if;
  update maintenance_requests
     set deleted_at = now(), deleted_by = auth.uid(), delete_reason = nullif(btrim(coalesce(p_reason, '')), '')
   where id = p_id returning * into r;
  return jsonb_build_object('id', r.id, 'request_no', r.request_no, 'deleted_at', r.deleted_at);
end $$;

-- bring the same request back (same number, status and records)
create or replace function restore_request(p_id uuid, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r maintenance_requests%rowtype;
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from maintenance_requests where id = p_id for update;
  if not found then raise exception 'REQUEST_NOT_FOUND'; end if;
  if r.deleted_at is null then raise exception 'REQUEST_NOT_ARCHIVED'; end if;
  update maintenance_requests
     set deleted_at = null, restored_at = now(), restored_by = auth.uid(), restore_note = nullif(btrim(coalesce(p_reason, '')), '')
   where id = p_id returning * into r;
  return jsonb_build_object('id', r.id, 'request_no', r.request_no, 'restored_at', r.restored_at);
end $$;

revoke execute on function archive_request(uuid, text), restore_request(uuid, text) from public, anon;
grant execute on function archive_request(uuid, text), restore_request(uuid, text) to authenticated;

-- the archived log (with the names of who deleted / restored)
drop view if exists v_requests_archive;
create view v_requests_archive with (security_invoker = true) as
select r.*,
  user_display_name(r.deleted_by)  as deleted_by_name,
  user_display_name(r.restored_by) as restored_by_name,
  s.name as site_name,
  c.name as company_name,
  v.code as vehicle_code
from maintenance_requests r
left join sites s on s.id = r.site_id
left join companies c on c.id = r.company_id
left join vehicles v on v.id = r.vehicle_id;

revoke all on v_requests_archive from anon;
revoke insert, update, delete, truncate, references, trigger on v_requests_archive from authenticated;
grant select on v_requests_archive to authenticated;

select 'REQUEST_ARCHIVE_OK' as result;

-- =====================================================================
-- 0016: authorization on the vehicle card (section 3, under the current user).
-- vehicles.card_auth_status ('authorized' / 'not_authorized') and vehicles.card_auth_expiry (date).
-- Authorized cards appear in v_document_status as 'vehicle_authorization', so they show in the documents
-- page, the bell, the dashboard tasks and the vehicle file: expired / expiring (setting vehicle_auth_alert_days,
-- default 30) / no date. A card marked not authorized is never an alert.
-- Adds two nullable columns, one setting and one function; replaces one view with the same columns.
-- No existing data is changed. ASCII only. Safe to run more than once.
-- =====================================================================
alter table vehicles add column if not exists card_auth_status text;
alter table vehicles add column if not exists card_auth_expiry date;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'vehicles_card_auth_status_check') then
    alter table vehicles add constraint vehicles_card_auth_status_check check (card_auth_status in ('authorized', 'not_authorized'));
  end if;
end $$;

insert into app_settings(key, value, description)
values ('vehicle_auth_alert_days', '30'::jsonb, 'days before the vehicle authorization expiry to alert')
on conflict (key) do nothing;

create or replace function vehicle_auth_alert_days() returns int
language sql stable security definer set search_path = public as $$
  select greatest(1, least(365, setting_int('vehicle_auth_alert_days', 30)))
$$;
revoke execute on function vehicle_auth_alert_days() from public, anon;
grant execute on function vehicle_auth_alert_days() to authenticated;

create or replace view v_document_status with (security_invoker = true) as
with req as (
  -- documents every vehicle needs
  select 'vehicle'::text as owner_type, v.id as owner_id, t.dt::text as doc_type,
         v.code || U&' \2014 ' || v.plate_no as subject_label, v.site_id, s.company_id, v.owner_company_id
  from vehicles v
  left join sites s on s.id = v.site_id
  cross join (values ('registration'), ('periodic_inspection')) t(dt)
  where v.deleted_at is null
  union all
  -- iqama for every active employee; licence for current drivers or anyone with a recorded licence
  select 'employee', e.id, t.dt, e.full_name || ' (' || e.code || ')', e.site_id, e.company_id, null
  from employees e
  cross join (values ('iqama'), ('driving_license')) t(dt)
  where e.deleted_at is null and e.status <> 'terminated'
    and (t.dt = 'iqama'
         or exists (select 1 from vehicles v where v.current_driver_id = e.id and v.deleted_at is null)
         or exists (select 1 from documents d where d.employee_id = e.id and d.doc_type = 'driving_license' and d.deleted_at is null))
),
docs as (
  select r.*, d.id as record_id, d.doc_no, d.issue_date, d.expiry_date, null::boolean as is_authorized
  from req r
  left join lateral (
    select * from documents d
    where d.doc_type::text = r.doc_type and d.deleted_at is null
      and ((r.owner_type = 'vehicle' and d.vehicle_id = r.owner_id) or (r.owner_type = 'employee' and d.employee_id = r.owner_id))
    order by d.expiry_date desc nulls last, d.created_at desc limit 1
  ) d on true
  union all
  -- authorization of the current driver
  select 'vehicle', v.id, 'authorization', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         va.authorization_id, va.auth_no, va.issue_date, va.expiry_date, va.is_authorized
  from vehicles v
  join v_vehicle_authorization va on va.vehicle_id = v.id
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.current_driver_id is not null
  union all
  -- vehicle insurance (when a date was entered)
  select 'vehicle', v.id, 'insurance', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         v.id, null::text, null::date, v.insurance_expiry, null::boolean
  from vehicles v
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.insurance_expiry is not null
  union all
  -- vehicle authorization from the vehicle card (only when the card says authorized; not authorized is not an alert)
  select 'vehicle', v.id, 'vehicle_authorization', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         v.id, null::text, null::date, v.card_auth_expiry, true
  from vehicles v
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.card_auth_status = 'authorized'
)
select
  owner_type, owner_id, doc_type, subject_label, site_id, company_id, owner_company_id,
  record_id, doc_no, issue_date, expiry_date,
  expiry_date - app_today() as days_left,
  case
    when record_id is null                          then 'missing'
    when is_authorized = false                      then 'not_authorized'
    when expiry_date is null                        then 'no_date'
    when expiry_date < app_today()                  then 'expired'
    when expiry_date - app_today() <= (case when doc_type = 'insurance' then 30 when doc_type = 'vehicle_authorization' then vehicle_auth_alert_days() else (doc_alert_days())[1] end) then 'expiring'
    else 'valid'
  end as status,
  -- alert level: the smallest period that includes the days left (insurance: 30 / 15 / 7 / 1)
  (select min(x) from unnest(case when doc_type = 'insurance' then array[30, 15, 7, 1]
                                    when doc_type = 'vehicle_authorization' then array[vehicle_auth_alert_days(), 7, 1] else doc_alert_days() end) x
    where expiry_date is not null and expiry_date >= app_today() and expiry_date - app_today() <= x) as alert_level
from docs;

revoke all on v_document_status from anon;
revoke insert, update, delete, truncate, references, trigger on v_document_status from authenticated;
grant select on v_document_status to authenticated;


select 'VEHICLE_AUTH_OK' as result;


-- =====================================================================
-- 0017: vehicle owners are kept apart from the main companies.
-- companies.is_vehicle_owner = true marks a name typed in the vehicle card field "owner" (a registered owner
-- such as a leasing company). These rows stay in the companies table (vehicles keep pointing to them),
-- but the page "companies and sites" lists only the main companies (is_vehicle_owner = false).
-- ensure_owner(name): finds a company/owner by name, or registers it as a vehicle owner.
-- Adds one column (default false) and one function. No existing data is changed. ASCII only. Safe to run again.
-- =====================================================================
alter table companies add column if not exists is_vehicle_owner boolean not null default false;

create or replace function ensure_owner(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')); cid uuid;
begin
  if n = '' then return null; end if;
  if not (has_perm('create') or has_perm('edit')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select id into cid from companies where lower(btrim(name)) = lower(n) limit 1;
  if cid is null then
    insert into companies(name, is_vehicle_owner) values (n, true) returning id into cid;
  end if;
  return cid;
end $$;
revoke execute on function ensure_owner(text) from public, anon;
grant execute on function ensure_owner(text) to authenticated;

select 'VEHICLE_OWNERS_OK' as result;


-- =====================================================================
-- 0018: renewal plan for the vehicle and its delegate (5 ordered steps).
--  * delegates: one record per delegate (name, driving licence expiry), linked to any number of vehicles
--    through vehicles.delegate_id. Licence number and mobile are in delegate_private (view_sensitive only).
--  * renewal_plans / renewal_steps: one active plan per vehicle, 5 steps in this order:
--      1 delegate driving licence, 2 periodic inspection, 3 insurance, 4 fines and fees, 5 registration.
--    A step is complete only when a user confirms it (save_renewal_step with p_confirm = true),
--    and only after the steps before it are complete.
--  * Two-way sync: confirming a step writes the new date to the existing records (delegates.license_expiry,
--    documents for inspection / registration, vehicles.insurance_expiry); updating those records from the
--    vehicle card or the delegate file marks the matching step of an active plan as complete (source 'card').
--    The delegate name is copied to vehicles.authorized_name (the existing field).
--  * The delegate licence appears in v_document_status as 'delegate_license' (alerts, bell, documents page).
--  * delegate_duplicates(): possible duplicate delegates (same name / licence number / mobile), merge_delegates().
--  * New tables are added to the backup list.
-- Adds tables, one nullable column, functions and views. No existing data is changed or deleted.
-- ASCII only. Safe to run more than once.
-- =====================================================================

-- ---------------------------------------------------------------------
-- delegates
-- ---------------------------------------------------------------------
create sequence if not exists delegate_code_seq;
create table if not exists delegates (
  id              uuid primary key default gen_random_uuid(),
  code            text not null unique default ('DLG-' || lpad(nextval('delegate_code_seq')::text, 4, '0')),
  full_name       text not null,
  license_expiry  date,
  notes           text,
  merged_into     uuid references delegates(id),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  deleted_at      timestamptz,
  archive_reason  text,
  constraint delegates_name_check check (btrim(full_name) <> '')
);
create table if not exists delegate_private (
  delegate_id  uuid primary key references delegates(id),
  license_no   text,
  mobile       text,
  updated_at   timestamptz not null default now(),
  constraint delegate_private_license_digits check (license_no is null or license_no ~ '^[0-9]{5,15}$'),
  constraint delegate_private_mobile_format check (mobile is null or mobile ~ '^\+9665[0-9]{8}$')
);
alter table vehicles add column if not exists delegate_id uuid;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'vehicles_delegate_id_fkey') then
    alter table vehicles add constraint vehicles_delegate_id_fkey foreign key (delegate_id) references delegates(id);
  end if;
end $$;
create index if not exists vehicles_delegate_idx on vehicles(delegate_id);

-- ---------------------------------------------------------------------
-- renewal plans and steps
-- ---------------------------------------------------------------------
create sequence if not exists renewal_plan_no_seq;
create table if not exists renewal_plans (
  id              uuid primary key default gen_random_uuid(),
  plan_no         text not null unique default ('RNP-' || lpad(nextval('renewal_plan_no_seq')::text, 6, '0')),
  vehicle_id      uuid not null references vehicles(id),
  status          text not null default 'active',
  notes           text,
  created_by      uuid,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  completed_at    timestamptz,
  deleted_at      timestamptz,
  deleted_by      uuid,
  archive_reason  text,
  constraint renewal_plans_status_check check (status in ('active', 'completed'))
);
create unique index if not exists renewal_plans_one_active on renewal_plans(vehicle_id) where status = 'active' and deleted_at is null;

create table if not exists renewal_steps (
  id            uuid primary key default gen_random_uuid(),
  plan_id       uuid not null references renewal_plans(id),
  step_no       int not null,
  step_key      text not null,
  status        text not null default 'pending',
  result        text,
  fines_status  text,
  new_expiry    date,
  notes         text,
  source        text,
  entered_by    uuid,
  entered_at    timestamptz,
  confirmed_by  uuid,
  confirmed_at  timestamptz,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint renewal_steps_no_check check (step_no between 1 and 5),
  constraint renewal_steps_key_check check (step_key in ('delegate_license', 'inspection', 'insurance', 'fines', 'registration')),
  constraint renewal_steps_status_check check (status in ('pending', 'entered', 'done')),
  constraint renewal_steps_result_check check (result is null or result in ('passed', 'failed')),
  constraint renewal_steps_fines_check check (fines_status is null or fines_status in ('none', 'paid')),
  constraint renewal_steps_source_check check (source is null or source in ('plan', 'card', 'delegate')),
  constraint renewal_steps_unique unique (plan_id, step_no)
);

-- the five steps, in order
create or replace function renewal_step_key(p_no int) returns text
language sql immutable as $$
  select (array['delegate_license', 'inspection', 'insurance', 'fines', 'registration'])[p_no]
$$;

-- ---------------------------------------------------------------------
-- triggers: updated_at, no hard delete, audit
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['delegates', 'delegate_private', 'renewal_plans', 'renewal_steps'] loop
    execute format('drop trigger if exists set_updated_at on %I', t);
    execute format('create trigger set_updated_at before update on %I for each row execute function trg_set_updated_at()', t);
    execute format('drop trigger if exists block_delete on %I', t);
    execute format('create trigger block_delete before delete on %I for each row execute function trg_block_delete()', t);
  end loop;
  foreach t in array array['delegates', 'renewal_plans', 'renewal_steps'] loop
    execute format('drop trigger if exists audit on %I', t);
    execute format('create trigger audit after insert or update or delete on %I for each row execute function trg_audit()', t);
  end loop;
end $$;

-- audit for the private delegate data without storing the numbers
create or replace function trg_audit_delegate_private() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into audit_log(table_name, record_id, action, changed_by, old_data, new_data, changes)
  values ('delegate_private', coalesce(new.delegate_id, old.delegate_id)::text, tg_op, auth.uid(), null, null,
          '{"licence_or_mobile": "(sensitive value changed)"}'::jsonb);
  return coalesce(new, old);
end $$;
revoke execute on function trg_audit_delegate_private() from public, anon, authenticated;
drop trigger if exists audit on delegate_private;
create trigger audit after insert or update on delegate_private for each row execute function trg_audit_delegate_private();

-- ---------------------------------------------------------------------
-- name matching (Arabic letter forms, spaces, diacritics)
-- ---------------------------------------------------------------------
create or replace function norm_person_name(p text) returns text
language sql immutable set search_path = public as $$
  select btrim(regexp_replace(
           translate(regexp_replace(lower(coalesce(p, '')), U&'[\064B-\0652\0640]', '', 'g'),
                     U&'\0623\0625\0622\0671\0649\0629', U&'\0627\0627\0627\0627\064A\0647'),
           '\s+', ' ', 'g'))
$$;
create index if not exists delegates_norm_name_idx on delegates(norm_person_name(full_name)) where deleted_at is null;

-- ---------------------------------------------------------------------
-- sync: delegate name -> vehicles.authorized_name (existing field)
-- ---------------------------------------------------------------------
create or replace function trg_vehicle_delegate_name() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.delegate_id is not null and (tg_op = 'INSERT' or new.delegate_id is distinct from old.delegate_id) then
    select full_name into new.authorized_name from delegates where id = new.delegate_id;
  end if;
  return new;
end $$;
revoke execute on function trg_vehicle_delegate_name() from public, anon, authenticated;
drop trigger if exists delegate_name on vehicles;
create trigger delegate_name before insert or update of delegate_id on vehicles for each row execute function trg_vehicle_delegate_name();

-- ---------------------------------------------------------------------
-- sync: records updated elsewhere -> the matching step of an active plan is complete
-- ---------------------------------------------------------------------
create or replace function _renewal_mark_done(p_vehicle uuid, p_step int, p_expiry date, p_source text) returns void
language plpgsql security definer set search_path = public as $$
declare pid uuid;
begin
  if p_vehicle is null or p_expiry is null or p_expiry < app_today() then return; end if;
  select id into pid from renewal_plans where vehicle_id = p_vehicle and status = 'active' and deleted_at is null;
  if pid is null then return; end if;
  update renewal_steps set status = 'done', new_expiry = p_expiry, source = p_source,
         result = case when p_step = 2 then coalesce(result, 'passed') else result end,
         confirmed_by = auth.uid(), confirmed_at = now()
   where plan_id = pid and step_no = p_step and status <> 'done';
  perform _renewal_check_complete(pid);
end $$;

create or replace function _renewal_check_complete(p_plan uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from renewal_steps where plan_id = p_plan and status <> 'done')
     and exists (select 1 from renewal_steps where plan_id = p_plan) then
    update renewal_plans set status = 'completed', completed_at = coalesce(completed_at, now())
     where id = p_plan and status = 'active';
  end if;
end $$;

create or replace function trg_renewal_sync_documents() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.vehicle_id is not null and new.deleted_at is null and new.doc_type in ('periodic_inspection', 'registration')
     and (tg_op = 'INSERT' or new.expiry_date is distinct from old.expiry_date) then
    perform _renewal_mark_done(new.vehicle_id, case when new.doc_type = 'periodic_inspection' then 2 else 5 end, new.expiry_date, 'card');
  end if;
  return new;
end $$;
drop trigger if exists renewal_sync on documents;
create trigger renewal_sync after insert or update on documents for each row execute function trg_renewal_sync_documents();

create or replace function trg_renewal_sync_insurance() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.deleted_at is null and new.insurance_expiry is distinct from old.insurance_expiry then
    perform _renewal_mark_done(new.id, 3, new.insurance_expiry, 'card');
  end if;
  return new;
end $$;
drop trigger if exists renewal_sync on vehicles;
create trigger renewal_sync after update of insurance_expiry on vehicles for each row execute function trg_renewal_sync_insurance();

create or replace function trg_renewal_sync_delegate() returns trigger
language plpgsql security definer set search_path = public as $$
declare vid uuid;
begin
  if new.full_name is distinct from old.full_name then
    update vehicles set authorized_name = new.full_name where delegate_id = new.id and authorized_name is distinct from new.full_name;
  end if;
  if new.license_expiry is distinct from old.license_expiry and new.deleted_at is null then
    for vid in select id from vehicles where delegate_id = new.id and deleted_at is null loop
      perform _renewal_mark_done(vid, 1, new.license_expiry, 'delegate');
    end loop;
  end if;
  return new;
end $$;
drop trigger if exists renewal_sync on delegates;
create trigger renewal_sync after update on delegates for each row execute function trg_renewal_sync_delegate();

revoke execute on function _renewal_mark_done(uuid, int, date, text) from public, anon, authenticated;
revoke execute on function _renewal_check_complete(uuid) from public, anon, authenticated;
revoke execute on function trg_renewal_sync_documents() from public, anon, authenticated;
revoke execute on function trg_renewal_sync_insurance() from public, anon, authenticated;
revoke execute on function trg_renewal_sync_delegate() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- functions called by the site
-- ---------------------------------------------------------------------
-- find a delegate by name (same person written slightly differently counts as the same), or add one
create or replace function ensure_delegate(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare n text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')); did uuid;
begin
  if n = '' then return null; end if;
  if not (has_perm('create') or has_perm('edit')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select id into did from delegates where deleted_at is null and norm_person_name(full_name) = norm_person_name(n)
   order by created_at limit 1;
  if did is null then
    insert into delegates(full_name) values (n) returning id into did;
  end if;
  return did;
end $$;

-- a new plan for one vehicle (only one active plan per vehicle)
create or replace function create_renewal_plan(p_vehicle uuid, p_notes text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare pid uuid; i int;
begin
  if not has_perm('create') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if not exists (select 1 from vehicles where id = p_vehicle and deleted_at is null) then raise exception 'RENEWAL_VEHICLE_NOT_FOUND'; end if;
  if exists (select 1 from renewal_plans where vehicle_id = p_vehicle and status = 'active' and deleted_at is null) then
    raise exception 'RENEWAL_PLAN_EXISTS';
  end if;
  insert into renewal_plans(vehicle_id, notes, created_by) values (p_vehicle, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid()) returning id into pid;
  for i in 1..5 loop
    insert into renewal_steps(plan_id, step_no, step_key) values (pid, i, renewal_step_key(i));
  end loop;
  return pid;
end $$;

-- save a step (p_confirm = false: saved, waiting for confirmation; true: complete)
-- p_data: {"new_expiry": "YYYY-MM-DD", "result": "passed|failed", "fines_status": "none|paid", "notes": "..."}
create or replace function save_renewal_step(p_plan uuid, p_step int, p_data jsonb, p_confirm boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  pl renewal_plans; st renewal_steps; v vehicles; dl delegates;
  d_exp date; d_res text; d_fines text; d_notes text; cur_exp date;
begin
  if not (has_perm('edit') or has_perm('create')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_confirm and not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into pl from renewal_plans where id = p_plan and deleted_at is null;
  if pl.id is null then raise exception 'RENEWAL_PLAN_NOT_FOUND'; end if;
  if pl.status <> 'active' then raise exception 'RENEWAL_PLAN_CLOSED'; end if;
  select * into st from renewal_steps where plan_id = p_plan and step_no = p_step for update;
  if st.id is null then raise exception 'RENEWAL_STEP_NOT_FOUND'; end if;
  if st.status = 'done' then raise exception 'RENEWAL_STEP_DONE'; end if;
  if exists (select 1 from renewal_steps where plan_id = p_plan and step_no < p_step and status <> 'done') then
    raise exception 'RENEWAL_STEP_ORDER';
  end if;
  select * into v from vehicles where id = pl.vehicle_id;
  d_exp := nullif(p_data->>'new_expiry', '')::date;
  d_res := nullif(p_data->>'result', '');
  d_fines := nullif(p_data->>'fines_status', '');
  d_notes := nullif(btrim(coalesce(p_data->>'notes', '')), '');

  if p_step = 1 then
    if v.delegate_id is null then raise exception 'RENEWAL_NO_DELEGATE'; end if;
    select * into dl from delegates where id = v.delegate_id;
    cur_exp := dl.license_expiry;
  elsif p_step = 2 then
    select max(expiry_date) into cur_exp from documents where vehicle_id = v.id and doc_type = 'periodic_inspection' and deleted_at is null;
  elsif p_step = 3 then
    cur_exp := v.insurance_expiry;
  elsif p_step = 5 then
    select max(expiry_date) into cur_exp from documents where vehicle_id = v.id and doc_type = 'registration' and deleted_at is null;
  end if;

  update renewal_steps set
    new_expiry = coalesce(d_exp, new_expiry),
    result = coalesce(d_res, result),
    fines_status = coalesce(d_fines, fines_status),
    notes = coalesce(d_notes, notes),
    status = 'entered', entered_by = auth.uid(), entered_at = now()
  where id = st.id returning * into st;

  if p_confirm then
    if p_step = 2 and coalesce(st.result, '') <> 'passed' then raise exception 'RENEWAL_INSPECTION_NOT_PASSED'; end if;
    if p_step = 4 and st.fines_status is null then raise exception 'RENEWAL_FINES_REQUIRED'; end if;
    if p_step <> 4 then
      if st.new_expiry is null and cur_exp is not null and cur_exp >= app_today() then
        update renewal_steps set new_expiry = cur_exp where id = st.id returning * into st;
      end if;
      if st.new_expiry is null then raise exception 'RENEWAL_DATE_REQUIRED'; end if;
      if st.new_expiry < app_today() then raise exception 'RENEWAL_DATE_PAST'; end if;
    end if;
    update renewal_steps set status = 'done', source = 'plan', confirmed_by = auth.uid(), confirmed_at = now()
     where id = st.id returning * into st;
    -- write the new date to the existing records (the vehicle card and alerts read them)
    if p_step = 1 and st.new_expiry is distinct from cur_exp then
      update delegates set license_expiry = st.new_expiry where id = v.delegate_id;
    elsif p_step = 2 and st.new_expiry is distinct from cur_exp then
      insert into documents(doc_type, vehicle_id, expiry_date, notes) values ('periodic_inspection', v.id, st.new_expiry, 'renewal plan ' || pl.plan_no);
    elsif p_step = 3 and st.new_expiry is distinct from cur_exp then
      update vehicles set insurance_expiry = st.new_expiry, change_note = 'renewal plan ' || pl.plan_no where id = v.id;
    elsif p_step = 5 and st.new_expiry is distinct from cur_exp then
      insert into documents(doc_type, vehicle_id, expiry_date, notes) values ('registration', v.id, st.new_expiry, 'renewal plan ' || pl.plan_no);
    end if;
    perform _renewal_check_complete(p_plan);
  end if;
  return to_jsonb(st);
end $$;

-- delete = archive (kept with who / when / why)
create or replace function archive_renewal_plan(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  update renewal_plans set deleted_at = now(), deleted_by = auth.uid(), archive_reason = nullif(btrim(coalesce(p_reason, '')), '')
   where id = p_id and deleted_at is null;
  if not found then raise exception 'RENEWAL_PLAN_NOT_FOUND'; end if;
end $$;

-- possible duplicate delegates: same name (letter forms ignored), same licence number or same mobile.
-- Returns a list of {delegate_id, other_id, reason} only (never the numbers themselves).
create or replace function delegate_duplicates() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not has_perm('view') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  with d as (select id, norm_person_name(full_name) as n from delegates where deleted_at is null),
       p as (select dp.delegate_id as id, regexp_replace(coalesce(dp.license_no, ''), '\D', '', 'g') as lic, coalesce(dp.mobile, '') as mob
               from delegate_private dp join delegates x on x.id = dp.delegate_id and x.deleted_at is null),
       pairs as (
         select a.id as delegate_id, b.id as other_id, 'name' as reason from d a join d b on a.n = b.n and a.id <> b.id and a.n <> ''
         union
         select a.id, b.id, 'license' from p a join p b on a.lic = b.lic and a.id <> b.id and a.lic <> ''
         union
         select a.id, b.id, 'mobile' from p a join p b on a.mob = b.mob and a.id <> b.id and a.mob <> '')
  select coalesce(jsonb_agg(to_jsonb(pairs)), '[]'::jsonb) into r from pairs;
  return r;
end $$;

-- merge a duplicate into the delegate that is kept: vehicles move, the duplicate is archived (not deleted)
create or replace function merge_delegates(p_keep uuid, p_dup uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare k delegates; d delegates;
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into k from delegates where id = p_keep and deleted_at is null;
  select * into d from delegates where id = p_dup and deleted_at is null;
  if k.id is null or d.id is null or k.id = d.id then raise exception 'DELEGATE_MERGE_INVALID'; end if;
  update vehicles set delegate_id = k.id where delegate_id = d.id;
  if k.license_expiry is null or (d.license_expiry is not null and d.license_expiry > k.license_expiry) then
    update delegates set license_expiry = d.license_expiry where id = k.id and d.license_expiry is not null;
  end if;
  if exists (select 1 from delegate_private where delegate_id = d.id) then
    insert into delegate_private(delegate_id) values (k.id) on conflict (delegate_id) do nothing;
    update delegate_private kp set
      license_no = coalesce(kp.license_no, dp.license_no), mobile = coalesce(kp.mobile, dp.mobile)
    from delegate_private dp where kp.delegate_id = k.id and dp.delegate_id = d.id;
  end if;
  update delegates set deleted_at = now(), merged_into = k.id, archive_reason = 'merged into ' || k.code where id = d.id;
  return k.id;
end $$;

do $$
declare f text;
begin
  foreach f in array array['ensure_delegate(text)', 'create_renewal_plan(uuid, text)', 'save_renewal_step(uuid, int, jsonb, boolean)',
      'archive_renewal_plan(uuid, text)', 'delegate_duplicates()', 'merge_delegates(uuid, uuid)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
  foreach f in array array['renewal_step_key(int)', 'norm_person_name(text)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- security: read with "view"; delegates edited with create / edit; numbers with view_sensitive;
-- plans and steps change only through the functions above
-- ---------------------------------------------------------------------
alter table delegates enable row level security;
alter table delegate_private enable row level security;
alter table renewal_plans enable row level security;
alter table renewal_steps enable row level security;
drop policy if exists p_select on delegates;
drop policy if exists p_insert on delegates;
drop policy if exists p_update on delegates;
create policy p_select on delegates for select to authenticated using (has_perm('view'));
create policy p_insert on delegates for insert to authenticated with check (has_perm('create'));
create policy p_update on delegates for update to authenticated using (has_perm('edit')) with check (has_perm('edit'));
drop policy if exists p_select on delegate_private;
drop policy if exists p_insert on delegate_private;
drop policy if exists p_update on delegate_private;
create policy p_select on delegate_private for select to authenticated using (has_perm('view_sensitive'));
create policy p_insert on delegate_private for insert to authenticated with check ((has_perm('create') or has_perm('edit')) and has_perm('view_sensitive'));
create policy p_update on delegate_private for update to authenticated using (has_perm('edit') and has_perm('view_sensitive')) with check (has_perm('edit') and has_perm('view_sensitive'));
drop policy if exists p_select on renewal_plans;
create policy p_select on renewal_plans for select to authenticated using (has_perm('view'));
drop policy if exists p_select on renewal_steps;
create policy p_select on renewal_steps for select to authenticated using (has_perm('view'));

revoke all on delegates, delegate_private, renewal_plans, renewal_steps from anon;
revoke all on delegates, delegate_private, renewal_plans, renewal_steps from authenticated;
grant select, insert, update on delegates, delegate_private to authenticated;
grant select on renewal_plans, renewal_steps to authenticated;
revoke all on sequence delegate_code_seq, renewal_plan_no_seq from anon;
grant usage on sequence delegate_code_seq to authenticated;

-- ---------------------------------------------------------------------
-- plans with their vehicle and progress (lists, dashboard, search)
-- ---------------------------------------------------------------------
create or replace view v_renewal_plans with (security_invoker = true) as
select
  p.id, p.plan_no, p.vehicle_id, p.status, p.notes, p.created_at, p.completed_at, p.created_by,
  user_display_name(p.created_by) as created_by_name,
  v.code, v.plate_no, v.op_status, v.location_status, v.op_state, v.op_state_text, v.site_id,
  v.delegate_id, dl.full_name as delegate_name, dl.license_expiry as delegate_license_expiry,
  (select count(*) from renewal_steps s where s.plan_id = p.id and s.status = 'done')::int as done_count,
  (select min(s.step_no) from renewal_steps s where s.plan_id = p.id and s.status <> 'done') as next_step,
  (select s.status from renewal_steps s where s.plan_id = p.id and s.status <> 'done' order by s.step_no limit 1) as next_status
from renewal_plans p
join vehicles v on v.id = p.vehicle_id
left join delegates dl on dl.id = v.delegate_id
where p.deleted_at is null and v.deleted_at is null;
revoke all on v_renewal_plans from anon;
revoke insert, update, delete, truncate, references, trigger on v_renewal_plans from authenticated;
grant select on v_renewal_plans to authenticated;

-- steps with the names of who entered / confirmed them
create or replace view v_renewal_steps with (security_invoker = true) as
select s.*, user_display_name(s.entered_by) as entered_by_name, user_display_name(s.confirmed_by) as confirmed_by_name
from renewal_steps s;
revoke all on v_renewal_steps from anon;
revoke insert, update, delete, truncate, references, trigger on v_renewal_steps from authenticated;
grant select on v_renewal_steps to authenticated;

-- delegates with the number of vehicles linked to them
create or replace view v_delegates with (security_invoker = true) as
select dl.id, dl.code, dl.full_name, dl.license_expiry, dl.notes, dl.created_at, dl.updated_at,
  (select count(*) from vehicles v where v.delegate_id = dl.id and v.deleted_at is null)::int as vehicle_count,
  case when dl.license_expiry is null then 'no_date'
       when dl.license_expiry < app_today() then 'expired'
       when dl.license_expiry - app_today() <= (doc_alert_days())[1] then 'expiring'
       else 'valid' end as license_status,
  dl.license_expiry - app_today() as license_days_left
from delegates dl
where dl.deleted_at is null;
revoke all on v_delegates from anon;
revoke insert, update, delete, truncate, references, trigger on v_delegates from authenticated;
grant select on v_delegates to authenticated;

-- ---------------------------------------------------------------------
-- alerts: the delegate driving licence of each vehicle (same alert periods as driving licences)
-- ---------------------------------------------------------------------
create or replace view v_document_status with (security_invoker = true) as
with req as (
  -- documents every vehicle needs
  select 'vehicle'::text as owner_type, v.id as owner_id, t.dt::text as doc_type,
         v.code || U&' \2014 ' || v.plate_no as subject_label, v.site_id, s.company_id, v.owner_company_id
  from vehicles v
  left join sites s on s.id = v.site_id
  cross join (values ('registration'), ('periodic_inspection')) t(dt)
  where v.deleted_at is null
  union all
  -- iqama for every active employee; licence for current drivers or anyone with a recorded licence
  select 'employee', e.id, t.dt, e.full_name || ' (' || e.code || ')', e.site_id, e.company_id, null
  from employees e
  cross join (values ('iqama'), ('driving_license')) t(dt)
  where e.deleted_at is null and e.status <> 'terminated'
    and (t.dt = 'iqama'
         or exists (select 1 from vehicles v where v.current_driver_id = e.id and v.deleted_at is null)
         or exists (select 1 from documents d where d.employee_id = e.id and d.doc_type = 'driving_license' and d.deleted_at is null))
),
docs as (
  select r.*, d.id as record_id, d.doc_no, d.issue_date, d.expiry_date, null::boolean as is_authorized
  from req r
  left join lateral (
    select * from documents d
    where d.doc_type::text = r.doc_type and d.deleted_at is null
      and ((r.owner_type = 'vehicle' and d.vehicle_id = r.owner_id) or (r.owner_type = 'employee' and d.employee_id = r.owner_id))
    order by d.expiry_date desc nulls last, d.created_at desc limit 1
  ) d on true
  union all
  -- authorization of the current driver
  select 'vehicle', v.id, 'authorization', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         va.authorization_id, va.auth_no, va.issue_date, va.expiry_date, va.is_authorized
  from vehicles v
  join v_vehicle_authorization va on va.vehicle_id = v.id
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.current_driver_id is not null
  union all
  -- vehicle insurance (when a date was entered)
  select 'vehicle', v.id, 'insurance', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         v.id, null::text, null::date, v.insurance_expiry, null::boolean
  from vehicles v
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.insurance_expiry is not null
  union all
  -- vehicle authorization from the vehicle card (only when the card says authorized; not authorized is not an alert)
  select 'vehicle', v.id, 'vehicle_authorization', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         v.id, null::text, null::date, v.card_auth_expiry, true
  from vehicles v
  left join sites s on s.id = v.site_id
  where v.deleted_at is null and v.card_auth_status = 'authorized'
  union all
  -- driving licence of the vehicle delegate (renewal plan): one row per vehicle that has a delegate
  select 'vehicle', v.id, 'delegate_license', v.code || U&' \2014 ' || v.plate_no, v.site_id, s.company_id, v.owner_company_id,
         dl.id, null::text, null::date, dl.license_expiry, null::boolean
  from vehicles v
  join delegates dl on dl.id = v.delegate_id and dl.deleted_at is null
  left join sites s on s.id = v.site_id
  where v.deleted_at is null
)
select
  owner_type, owner_id, doc_type, subject_label, site_id, company_id, owner_company_id,
  record_id, doc_no, issue_date, expiry_date,
  expiry_date - app_today() as days_left,
  case
    when record_id is null                          then 'missing'
    when is_authorized = false                      then 'not_authorized'
    when expiry_date is null                        then 'no_date'
    when expiry_date < app_today()                  then 'expired'
    when expiry_date - app_today() <= (case when doc_type = 'insurance' then 30 when doc_type = 'vehicle_authorization' then vehicle_auth_alert_days() else (doc_alert_days())[1] end) then 'expiring'
    else 'valid'
  end as status,
  -- alert level: the smallest period that includes the days left (insurance: 30 / 15 / 7 / 1)
  (select min(x) from unnest(case when doc_type = 'insurance' then array[30, 15, 7, 1]
                                    when doc_type = 'vehicle_authorization' then array[vehicle_auth_alert_days(), 7, 1] else doc_alert_days() end) x
    where expiry_date is not null and expiry_date >= app_today() and expiry_date - app_today() <= x) as alert_level
from docs;



revoke all on v_document_status from anon;
revoke insert, update, delete, truncate, references, trigger on v_document_status from authenticated;
grant select on v_document_status to authenticated;

-- ---------------------------------------------------------------------
-- backups include the new tables (delegates before vehicles, plans after)
-- ---------------------------------------------------------------------
create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;

select 'RENEWAL_PLANS_OK' as result;


-- =====================================================================
-- 0019: renewal plan steps are all open. Any step can be recorded and confirmed in any order
-- (the site marks the next step in order with a warning). Only save_renewal_step changes:
-- the check that refused a step before the previous ones were complete (RENEWAL_STEP_ORDER) is removed.
-- Everything else stays: confirmation required, dates written to the vehicle card and delegate file.
-- No tables or data change. ASCII only. Safe to run more than once.
-- =====================================================================
create or replace function save_renewal_step(p_plan uuid, p_step int, p_data jsonb, p_confirm boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  pl renewal_plans; st renewal_steps; v vehicles; dl delegates;
  d_exp date; d_res text; d_fines text; d_notes text; cur_exp date;
begin
  if not (has_perm('edit') or has_perm('create')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_confirm and not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into pl from renewal_plans where id = p_plan and deleted_at is null;
  if pl.id is null then raise exception 'RENEWAL_PLAN_NOT_FOUND'; end if;
  if pl.status <> 'active' then raise exception 'RENEWAL_PLAN_CLOSED'; end if;
  select * into st from renewal_steps where plan_id = p_plan and step_no = p_step for update;
  if st.id is null then raise exception 'RENEWAL_STEP_NOT_FOUND'; end if;
  if st.status = 'done' then raise exception 'RENEWAL_STEP_DONE'; end if;
  select * into v from vehicles where id = pl.vehicle_id;
  d_exp := nullif(p_data->>'new_expiry', '')::date;
  d_res := nullif(p_data->>'result', '');
  d_fines := nullif(p_data->>'fines_status', '');
  d_notes := nullif(btrim(coalesce(p_data->>'notes', '')), '');

  if p_step = 1 then
    if v.delegate_id is null then raise exception 'RENEWAL_NO_DELEGATE'; end if;
    select * into dl from delegates where id = v.delegate_id;
    cur_exp := dl.license_expiry;
  elsif p_step = 2 then
    select max(expiry_date) into cur_exp from documents where vehicle_id = v.id and doc_type = 'periodic_inspection' and deleted_at is null;
  elsif p_step = 3 then
    cur_exp := v.insurance_expiry;
  elsif p_step = 5 then
    select max(expiry_date) into cur_exp from documents where vehicle_id = v.id and doc_type = 'registration' and deleted_at is null;
  end if;

  update renewal_steps set
    new_expiry = coalesce(d_exp, new_expiry),
    result = coalesce(d_res, result),
    fines_status = coalesce(d_fines, fines_status),
    notes = coalesce(d_notes, notes),
    status = 'entered', entered_by = auth.uid(), entered_at = now()
  where id = st.id returning * into st;

  if p_confirm then
    if p_step = 2 and coalesce(st.result, '') <> 'passed' then raise exception 'RENEWAL_INSPECTION_NOT_PASSED'; end if;
    if p_step = 4 and st.fines_status is null then raise exception 'RENEWAL_FINES_REQUIRED'; end if;
    if p_step <> 4 then
      if st.new_expiry is null and cur_exp is not null and cur_exp >= app_today() then
        update renewal_steps set new_expiry = cur_exp where id = st.id returning * into st;
      end if;
      if st.new_expiry is null then raise exception 'RENEWAL_DATE_REQUIRED'; end if;
      if st.new_expiry < app_today() then raise exception 'RENEWAL_DATE_PAST'; end if;
    end if;
    update renewal_steps set status = 'done', source = 'plan', confirmed_by = auth.uid(), confirmed_at = now()
     where id = st.id returning * into st;
    -- write the new date to the existing records (the vehicle card and alerts read them)
    if p_step = 1 and st.new_expiry is distinct from cur_exp then
      update delegates set license_expiry = st.new_expiry where id = v.delegate_id;
    elsif p_step = 2 and st.new_expiry is distinct from cur_exp then
      insert into documents(doc_type, vehicle_id, expiry_date, notes) values ('periodic_inspection', v.id, st.new_expiry, 'renewal plan ' || pl.plan_no);
    elsif p_step = 3 and st.new_expiry is distinct from cur_exp then
      update vehicles set insurance_expiry = st.new_expiry, change_note = 'renewal plan ' || pl.plan_no where id = v.id;
    elsif p_step = 5 and st.new_expiry is distinct from cur_exp then
      insert into documents(doc_type, vehicle_id, expiry_date, notes) values ('registration', v.id, st.new_expiry, 'renewal plan ' || pl.plan_no);
    end if;
    perform _renewal_check_complete(p_plan);
  end if;
  return to_jsonb(st);
end $$;
revoke execute on function save_renewal_step(uuid, int, jsonb, boolean) from public, anon;
grant execute on function save_renewal_step(uuid, int, jsonb, boolean) to authenticated;

select 'RENEWAL_OPEN_STEPS_OK' as result;


-- =====================================================================
-- 0020: renewal plan steps complete automatically when the current document is still valid
-- (more than 30 days left): 1 delegate driving licence, 2 periodic inspection, 3 insurance, 5 registration.
-- Step 4 (fines and fees) has no date and is still confirmed by the user.
--  * _renewal_auto_complete(plan): marks those steps done with source 'auto' (who / when kept).
--  * runs when a plan is created, when a vehicle gets a delegate, and from refresh_renewal_plan(plan)
--    (called by the plan page), and once now for the active plans.
--  * renewal_steps.source accepts 'auto'.
-- No other data changes. ASCII only. Safe to run more than once.
-- =====================================================================
alter table renewal_steps drop constraint if exists renewal_steps_source_check;
alter table renewal_steps add constraint renewal_steps_source_check check (source is null or source in ('plan', 'card', 'delegate', 'auto'));

create or replace function _renewal_auto_complete(p_plan uuid) returns int
language plpgsql security definer set search_path = public as $$
declare v vehicles; dl_exp date; n int := 0; k int; e date;
begin
  select v2.* into v from renewal_plans p join vehicles v2 on v2.id = p.vehicle_id
   where p.id = p_plan and p.status = 'active' and p.deleted_at is null;
  if v.id is null then return 0; end if;
  select license_expiry into dl_exp from delegates where id = v.delegate_id and deleted_at is null;
  foreach k in array array[1, 2, 3, 5] loop
    e := case k
      when 1 then dl_exp
      when 2 then (select max(expiry_date) from documents where vehicle_id = v.id and doc_type = 'periodic_inspection' and deleted_at is null)
      when 3 then v.insurance_expiry
      when 5 then (select max(expiry_date) from documents where vehicle_id = v.id and doc_type = 'registration' and deleted_at is null)
    end;
    if e is not null and e - app_today() > 30 then
      update renewal_steps set status = 'done', source = 'auto', new_expiry = e,
             result = case when k = 2 then coalesce(result, 'passed') else result end,
             confirmed_by = auth.uid(), confirmed_at = now()
       where plan_id = p_plan and step_no = k and status <> 'done';
      if found then n := n + 1; end if;
    end if;
  end loop;
  perform _renewal_check_complete(p_plan);
  return n;
end $$;
revoke execute on function _renewal_auto_complete(uuid) from public, anon, authenticated;

-- called by the plan page: completes the steps whose document is valid
create or replace function refresh_renewal_plan(p_plan uuid) returns int
language plpgsql security definer set search_path = public as $$
begin
  if not (has_perm('edit') or has_perm('create')) then return 0; end if;
  return _renewal_auto_complete(p_plan);
end $$;
revoke execute on function refresh_renewal_plan(uuid) from public, anon;
grant execute on function refresh_renewal_plan(uuid) to authenticated;

create or replace function create_renewal_plan(p_vehicle uuid, p_notes text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare pid uuid; i int;
begin
  if not has_perm('create') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if not exists (select 1 from vehicles where id = p_vehicle and deleted_at is null) then raise exception 'RENEWAL_VEHICLE_NOT_FOUND'; end if;
  if exists (select 1 from renewal_plans where vehicle_id = p_vehicle and status = 'active' and deleted_at is null) then
    raise exception 'RENEWAL_PLAN_EXISTS';
  end if;
  insert into renewal_plans(vehicle_id, notes, created_by) values (p_vehicle, nullif(btrim(coalesce(p_notes, '')), ''), auth.uid()) returning id into pid;
  for i in 1..5 loop
    insert into renewal_steps(plan_id, step_no, step_key) values (pid, i, renewal_step_key(i));
  end loop;
  perform _renewal_auto_complete(pid);
  return pid;
end $$;

-- a vehicle that gets a delegate: his valid licence completes step 1 of the active plan
create or replace function trg_renewal_vehicle_delegate() returns trigger
language plpgsql security definer set search_path = public as $$
declare pid uuid;
begin
  if new.delegate_id is distinct from old.delegate_id and new.delegate_id is not null then
    select id into pid from renewal_plans where vehicle_id = new.id and status = 'active' and deleted_at is null;
    if pid is not null then perform _renewal_auto_complete(pid); end if;
  end if;
  return new;
end $$;
revoke execute on function trg_renewal_vehicle_delegate() from public, anon, authenticated;
do $$ begin
  if not exists (select 1 from pg_trigger where tgname = 'renewal_delegate' and tgrelid = 'public.vehicles'::regclass) then
    create trigger renewal_delegate after update of delegate_id on vehicles for each row execute function trg_renewal_vehicle_delegate();
  end if;
end $$;

-- the active plans now
do $$
declare r record;
begin
  for r in select id from renewal_plans where status = 'active' and deleted_at is null loop
    perform _renewal_auto_complete(r.id);
  end loop;
end $$;

select 'RENEWAL_AUTO_COMPLETE_OK' as result;


-- =====================================================================
-- 0021: a note on each renewal plan (one per vehicle), written and changed from the plan page.
-- The note is internal: it is not printed in the plan PDF.
-- set_renewal_plan_note(plan, note): needs create or edit; the change is kept in the audit log.
-- Uses the existing column renewal_plans.notes. No data changes. ASCII only. Safe to run more than once.
-- =====================================================================
create or replace function set_renewal_plan_note(p_plan uuid, p_note text) returns text
language plpgsql security definer set search_path = public as $$
declare n text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if not (has_perm('edit') or has_perm('create')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if n is not null and length(n) > 2000 then raise exception 'RENEWAL_NOTE_TOO_LONG'; end if;
  update renewal_plans set notes = n where id = p_plan and deleted_at is null;
  if not found then raise exception 'RENEWAL_PLAN_NOT_FOUND'; end if;
  return n;
end $$;
revoke execute on function set_renewal_plan_note(uuid, text) from public, anon;
grant execute on function set_renewal_plan_note(uuid, text) to authenticated;

select 'RENEWAL_PLAN_NOTE_OK' as result;


-- =====================================================================
-- 0022: the delegate step (step 1, delegate driving licence) of a renewal plan can be skipped.
-- skip_renewal_step(plan, step, reason): only step 1; needs edit. The step counts as complete
-- (status 'done', source 'skip'), the reason is kept in its note, and who / when are saved.
-- renewal_steps.source accepts 'skip'. No data changes. ASCII only. Safe to run more than once.
-- =====================================================================
alter table renewal_steps drop constraint if exists renewal_steps_source_check;
alter table renewal_steps add constraint renewal_steps_source_check check (source is null or source in ('plan', 'card', 'delegate', 'auto', 'skip'));

create or replace function skip_renewal_step(p_plan uuid, p_step int, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_step <> 1 then raise exception 'RENEWAL_SKIP_NOT_ALLOWED'; end if;
  if not exists (select 1 from renewal_plans where id = p_plan and status = 'active' and deleted_at is null) then raise exception 'RENEWAL_PLAN_CLOSED'; end if;
  update renewal_steps set status = 'done', source = 'skip',
         notes = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), notes),
         confirmed_by = auth.uid(), confirmed_at = now()
   where plan_id = p_plan and step_no = p_step and status <> 'done';
  if not found then raise exception 'RENEWAL_STEP_DONE'; end if;
  perform _renewal_check_complete(p_plan);
end $$;
revoke execute on function skip_renewal_step(uuid, int, text) from public, anon;
grant execute on function skip_renewal_step(uuid, int, text) to authenticated;

select 'RENEWAL_SKIP_DELEGATE_OK' as result;


-- =====================================================================
-- 0023: the fines and fees step (step 4) can also be skipped, like the delegate step (step 1).
-- Only skip_renewal_step changes: steps 1 and 4 are allowed. No data changes. ASCII only. Safe to run again.
-- =====================================================================
create or replace function skip_renewal_step(p_plan uuid, p_step int, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not has_perm('edit') then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_step not in (1, 4) then raise exception 'RENEWAL_SKIP_NOT_ALLOWED'; end if;
  if not exists (select 1 from renewal_plans where id = p_plan and status = 'active' and deleted_at is null) then raise exception 'RENEWAL_PLAN_CLOSED'; end if;
  update renewal_steps set status = 'done', source = 'skip',
         notes = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), notes),
         confirmed_by = auth.uid(), confirmed_at = now()
   where plan_id = p_plan and step_no = p_step and status <> 'done';
  if not found then raise exception 'RENEWAL_STEP_DONE'; end if;
  perform _renewal_check_complete(p_plan);
end $$;
revoke execute on function skip_renewal_step(uuid, int, text) from public, anon;
grant execute on function skip_renewal_step(uuid, int, text) to authenticated;

select 'RENEWAL_SKIP_FINES_OK' as result;

-- =====================================================================
-- 0024: changing the delegate of a vehicle re-checks step 1 (delegate licence) of its active plan.
--  * new delegate with a licence valid more than 30 days: step 1 done (source 'auto').
--  * otherwise (no delegate, no date, expired or within 30 days): a completed step 1 goes back to
--    'pending' (it belonged to the previous delegate). The change is kept in the audit log.
--  * a skipped step 1 (source 'skip') is kept as it is.
-- No other data changes. ASCII only. Safe to run more than once.
-- =====================================================================
create or replace function trg_renewal_vehicle_delegate() returns trigger
language plpgsql security definer set search_path = public as $$
declare pid uuid; lic date;
begin
  if new.delegate_id is distinct from old.delegate_id then
    select id into pid from renewal_plans where vehicle_id = new.id and status = 'active' and deleted_at is null;
    if pid is not null then
      select license_expiry into lic from delegates where id = new.delegate_id and deleted_at is null;
      if lic is null or lic - app_today() <= 30 then
        update renewal_steps set status = 'pending', new_expiry = null, source = null,
               entered_by = null, entered_at = null, confirmed_by = null, confirmed_at = null
         where plan_id = pid and step_no = 1 and status <> 'pending' and coalesce(source, '') <> 'skip';
      end if;
      perform _renewal_auto_complete(pid);
    end if;
  end if;
  return new;
end $$;
revoke execute on function trg_renewal_vehicle_delegate() from public, anon, authenticated;
drop trigger if exists renewal_delegate on vehicles;
create trigger renewal_delegate after update of delegate_id on vehicles for each row execute function trg_renewal_vehicle_delegate();

select 'RENEWAL_DELEGATE_CHANGE_OK' as result;

-- 0025: phone notifications (Web Push).
--  * push_subscriptions: one row per device that turned notifications on (owner = auth.uid()).
--    Turning a device off archives the row (is_active = false); nothing is deleted.
--  * push_private: the push keys and the daily-job key. Only the server (service_role) can read it.
--  * push_log: what was sent and when (also stops the daily summary being sent twice).
--  * push_targets(): which active devices should receive a message (server only).
--  * daily job (pg_cron + pg_net, only where available): 06:30 Riyadh calls the edge function "push".
-- No existing table, column or row changes. ASCII only. Safe to run more than once.
-- =====================================================================
create table if not exists push_subscriptions (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null default auth.uid(),
  endpoint     text not null unique,
  p256dh       text not null,
  auth_key     text not null,
  device_label text,
  is_active    boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  last_sent_at timestamptz,
  last_error   text,
  fail_count   int not null default 0
);
alter table push_subscriptions enable row level security;
revoke all on push_subscriptions from anon, public;
revoke insert, update, delete, truncate, references, trigger on push_subscriptions from authenticated;
grant select on push_subscriptions to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'push_subscriptions' and policyname = 'p_select_own') then
    create policy p_select_own on push_subscriptions for select to authenticated using (user_id = auth.uid());
  end if;
end $$;

create table if not exists push_private (
  id         int primary key default 1 check (id = 1),
  vapid_public  text,
  vapid_private text,
  cron_key   text not null,
  created_at timestamptz not null default now()
);
alter table push_private enable row level security;
revoke all on push_private from anon, authenticated, public;
insert into push_private (id, cron_key)
values (1, replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
on conflict (id) do nothing;

create table if not exists push_log (
  id      bigserial primary key,
  kind    text not null,
  ref     text,
  sent_at timestamptz not null default now(),
  sent    int not null default 0,
  failed  int not null default 0,
  info    text
);
alter table push_log enable row level security;
revoke all on push_log from anon, authenticated, public;

-- register / refresh this device for the signed-in user
create or replace function save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_label text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  if auth.uid() is null or not exists (select 1 from profiles where user_id = auth.uid() and is_active) then
    raise exception 'PERMISSION_DENIED' using errcode = '42501';
  end if;
  if coalesce(btrim(p_endpoint), '') = '' or p_endpoint not like 'https://%' or coalesce(p_p256dh, '') = '' or coalesce(p_auth, '') = '' then
    raise exception 'PUSH_BAD_SUBSCRIPTION' using errcode = '22023';
  end if;
  insert into push_subscriptions (user_id, endpoint, p256dh, auth_key, device_label)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_label, 120))
  on conflict (endpoint) do update
     set user_id = excluded.user_id, p256dh = excluded.p256dh, auth_key = excluded.auth_key,
         device_label = coalesce(excluded.device_label, push_subscriptions.device_label),
         is_active = true, fail_count = 0, last_error = null, updated_at = now()
  returning id into rid;
  return rid;
end $$;
revoke execute on function save_push_subscription(text, text, text, text) from public, anon;
grant execute on function save_push_subscription(text, text, text, text) to authenticated;

-- turn notifications off on this device (archive, not delete)
create or replace function disable_push_subscription(p_endpoint text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  update push_subscriptions set is_active = false, updated_at = now()
   where endpoint = p_endpoint and user_id = auth.uid();
  return found;
end $$;
revoke execute on function disable_push_subscription(text) from public, anon;
grant execute on function disable_push_subscription(text) to authenticated;

-- devices that should receive a message (server only). p_perm null = every active user.
create or replace function push_targets(p_perm text default null)
returns setof push_subscriptions language sql stable security definer set search_path = public as $$
  select s.* from push_subscriptions s
  join profiles pr on pr.user_id = s.user_id and pr.is_active
  where s.is_active
    and (p_perm is null or pr.is_admin
         or exists (select 1 from user_permissions up where up.user_id = s.user_id and up.permission::text = p_perm))
$$;
revoke execute on function push_targets(text) from public, anon, authenticated;
grant execute on function push_targets(text) to service_role;

-- daily summary at 06:30 Riyadh (03:30 UTC). Skipped where pg_cron / pg_net are not available.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron')
     and exists (select 1 from pg_available_extensions where name = 'pg_net') then
    create extension if not exists pg_net with schema extensions;
    create extension if not exists pg_cron;
    perform cron.schedule('push-daily-alerts', '30 3 * * *', $job$
      select net.http_post(
        url := 'https://pemyrokrbqzwvtretawa.supabase.co/functions/v1/push',
        headers := jsonb_build_object('Content-Type', 'application/json',
                                      'x-cron-key', (select cron_key from public.push_private where id = 1)),
        body := '{"action":"daily"}'::jsonb)
    $job$);
  end if;
end $$;

select 'PUSH_NOTIFICATIONS_OK' as result;


-- 0026: maintenance costs page ("takalif al-siyana"): maintenance + oil + tires + batteries from the owner's Excel file.
--  * cost_lines: one row per Excel row (sheet + row number = stable key). Linked to the vehicle by its internal id
--    (matched from the plate digits; unmatched rows keep vehicle_id null and the plate text).
--  * sync_cost_lines(jsonb): insert new rows, update changed rows, and ARCHIVE (is_active = false) rows that are no
--    longer in the Excel sheet. Nothing is ever deleted. Needs the 'import' or 'edit' permission.
--  * readable by anyone with 'view'. No direct insert/update/delete from the browser.
-- No existing table, column or row changes. ASCII only. Safe to run more than once.
-- =====================================================================
create table if not exists cost_lines (
  id             uuid primary key default gen_random_uuid(),
  category       text not null check (category in ('maintenance', 'oil', 'tires', 'batteries')),
  source_sheet   text not null,
  source_row     int  not null,
  vehicle_id     uuid references vehicles(id),
  plate_text     text,
  company_name   text,
  site_name      text,
  brand          text,
  user_name      text,
  line_date      date,
  description    text,
  quantity       numeric(10,2),
  supplier       text,
  invoice_no     text,
  amount         numeric(12,2) not null default 0,
  payment_status text,
  payment_method text,
  payer          text,
  doc_type       text,
  attachment_url text,
  notes          text,
  row_hash       text,
  is_active      boolean not null default true,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  synced_at      timestamptz not null default now(),
  unique (source_sheet, source_row)
);
create index if not exists cost_lines_vehicle_idx on cost_lines(vehicle_id, line_date desc);
create index if not exists cost_lines_cat_idx on cost_lines(category, line_date desc);
alter table cost_lines enable row level security;
revoke all on cost_lines from anon, public;
revoke insert, update, delete, truncate, references, trigger on cost_lines from authenticated;
grant select on cost_lines to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'cost_lines' and policyname = 'p_select') then
    create policy p_select on cost_lines for select to authenticated using (has_perm('view'));
  end if;
end $$;

-- p_rows: [{category, source_sheet, source_row, plate, company, site, brand, user_name, date (YYYY-MM-DD), description,
--           quantity, supplier, invoice_no, amount, payment_status, payment_method, payer, doc_type, attachment_url, notes}]
-- p_sheets: the sheets that were read in full (rows of these sheets missing from p_rows are archived).
create or replace function sync_cost_lines(p_rows jsonb, p_sheets text[] default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; v_id uuid; v_hash text; v_old cost_lines; n_new int := 0; n_upd int := 0; n_same int := 0; n_arch int := 0; n_back int := 0;
  v_digits text; v_cnt int;
begin
  if auth.uid() is not null and not (has_perm('import') or has_perm('edit')) then
    raise exception 'not allowed';
  end if;
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_hash := md5(r::text);
    v_digits := regexp_replace(coalesce(r->>'plate', ''), '\D', '', 'g');
    v_id := null;
    if v_digits <> '' then
      select count(*), min(id::text)::uuid into v_cnt, v_id from vehicles
       where deleted_at is null and regexp_replace(coalesce(plate_no, ''), '\D', '', 'g') = v_digits;
      if v_cnt <> 1 then v_id := null; end if;
    end if;
    select * into v_old from cost_lines where source_sheet = r->>'source_sheet' and source_row = (r->>'source_row')::int;
    if not found then
      insert into cost_lines (category, source_sheet, source_row, vehicle_id, plate_text, company_name, site_name, brand, user_name,
        line_date, description, quantity, supplier, invoice_no, amount, payment_status, payment_method, payer, doc_type, attachment_url, notes, row_hash)
      values (r->>'category', r->>'source_sheet', (r->>'source_row')::int, v_id, r->>'plate', r->>'company', r->>'site', r->>'brand', r->>'user_name',
        nullif(r->>'date', '')::date, r->>'description', nullif(r->>'quantity', '')::numeric, r->>'supplier', r->>'invoice_no',
        coalesce(nullif(r->>'amount', '')::numeric, 0), r->>'payment_status', r->>'payment_method', r->>'payer', r->>'doc_type', r->>'attachment_url', r->>'notes', v_hash);
      n_new := n_new + 1;
    elsif v_old.row_hash is distinct from v_hash or not v_old.is_active or v_old.vehicle_id is distinct from v_id then
      if not v_old.is_active then n_back := n_back + 1; end if;
      update cost_lines set category = r->>'category', vehicle_id = v_id, plate_text = r->>'plate', company_name = r->>'company',
        site_name = r->>'site', brand = r->>'brand', user_name = r->>'user_name', line_date = nullif(r->>'date', '')::date,
        description = r->>'description', quantity = nullif(r->>'quantity', '')::numeric, supplier = r->>'supplier', invoice_no = r->>'invoice_no',
        amount = coalesce(nullif(r->>'amount', '')::numeric, 0), payment_status = r->>'payment_status', payment_method = r->>'payment_method',
        payer = r->>'payer', doc_type = r->>'doc_type', attachment_url = r->>'attachment_url', notes = r->>'notes',
        row_hash = v_hash, is_active = true, updated_at = now(), synced_at = now()
       where id = v_old.id;
      n_upd := n_upd + 1;
    else
      update cost_lines set synced_at = now() where id = v_old.id;
      n_same := n_same + 1;
    end if;
  end loop;
  -- rows that disappeared from a sheet that was read in full: archived, never deleted
  if p_sheets is not null then
    update cost_lines c set is_active = false, updated_at = now()
     where c.is_active and c.source_sheet = any(p_sheets)
       and not exists (select 1 from jsonb_array_elements(p_rows) x
                        where x->>'source_sheet' = c.source_sheet and (x->>'source_row')::int = c.source_row);
    get diagnostics n_arch = row_count;
  end if;
  return jsonb_build_object('new', n_new, 'updated', n_upd, 'unchanged', n_same, 'archived', n_arch, 'restored', n_back);
end $$;
revoke execute on function sync_cost_lines(jsonb, text[]) from public, anon;
grant execute on function sync_cost_lines(jsonb, text[]) to authenticated;

-- backups include the new table
create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'cost_lines', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;

select 'COST_LINES_OK' as result;

-- 0027: security hardening (owner request after the security check, 2026/11/17).
-- Pin search_path on 16 helper functions flagged by the Supabase security advisor
-- (function_search_path_mutable). Metadata only: no tables, rows or function bodies change.
-- Safe to run more than once.
alter function public._rec_label(text, jsonb) set search_path = public;
alter function public.app_schema_version() set search_path = public;
alter function public.app_today() set search_path = public;
alter function public.backup_table_list() set search_path = public;
alter function public.can_see_attachment(text) set search_path = public;
alter function public.correct_odometer(uuid, integer, text) set search_path = public;
alter function public.current_uid() set search_path = public;
alter function public.dashboard_stats(uuid, uuid, integer, integer) set search_path = public;
alter function public.fmt_date(date) set search_path = public;
alter function public.fmt_datetime(timestamp with time zone) set search_path = public;
alter function public.parse_app_date(text) set search_path = public;
alter function public.renewal_step_key(integer) set search_path = public;
alter function public.restore_table_list() set search_path = public;
alter function public.trg_block_delete() set search_path = public;
alter function public.trg_set_updated_at() set search_path = public;
alter function public.trg_vehicle_before() set search_path = public;

select 'SEARCH_PATH_OK' as result;

-- 0028: "maktab al-ustool" virtual AI office (owner request after a video of an AI company with 15 AI employees).
--  * office_tasks: one row per task given to an AI "employee" (agent). Statuses: new, working, needs_you, done, rejected.
--    The owner approves or rejects tasks in needs_you from the site (office_decide). Nothing runs without that approval.
--  * office_reports: the 8 AM daily brief and the weekly "library" review, written by Claude (service role).
--  * Browser access: read with 'view'; add a task with office_add_task ('create'); decide/archive with is_admin().
--    No delete anywhere: archive = is_active false.
-- No existing table, column or row changes. ASCII only. Safe to run more than once.
-- =====================================================================
create table if not exists office_tasks (
  id            uuid primary key default gen_random_uuid(),
  task_no       bigint generated by default as identity,
  agent         text not null check (agent in ('manager','maintenance','excel','custody','docs','oil','reports','food')),
  title         text not null,
  details       text,
  status        text not null default 'new' check (status in ('new','working','needs_you','done','rejected')),
  needs_note    text,
  decision      text check (decision in ('approved','rejected')),
  decision_note text,
  decided_by    uuid,
  decided_at    timestamptz,
  result        text,
  source        text not null default 'site',
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  done_at       timestamptz,
  is_active     boolean not null default true
);
create index if not exists office_tasks_agent_idx on office_tasks(agent, status);
alter table office_tasks enable row level security;
revoke all on office_tasks from anon, public;
revoke insert, update, delete, truncate, references, trigger on office_tasks from authenticated;
grant select on office_tasks to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'office_tasks' and policyname = 'p_select') then
    create policy p_select on office_tasks for select to authenticated using (has_perm('view'));
  end if;
end $$;

create table if not exists office_reports (
  id          uuid primary key default gen_random_uuid(),
  kind        text not null check (kind in ('daily','weekly')),
  report_date date not null,
  title       text,
  body        jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now(),
  unique (kind, report_date)
);
alter table office_reports enable row level security;
revoke all on office_reports from anon, public;
revoke insert, update, delete, truncate, references, trigger on office_reports from authenticated;
grant select on office_reports to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'office_reports' and policyname = 'p_select') then
    create policy p_select on office_reports for select to authenticated using (has_perm('view'));
  end if;
end $$;

create or replace function office_add_task(p_agent text, p_title text, p_details text default null)
returns office_tasks language plpgsql security definer set search_path = public as $$
declare r office_tasks;
begin
  if not (is_admin() or has_perm('create')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_title), '') = '' then raise exception 'TITLE_REQUIRED'; end if;
  insert into office_tasks (agent, title, details) values (coalesce(nullif(p_agent, ''), 'manager'), trim(p_title), nullif(trim(p_details), ''))
  returning * into r;
  return r;
end $$;

create or replace function office_decide(p_id uuid, p_decision text, p_note text default null)
returns office_tasks language plpgsql security definer set search_path = public as $$
declare r office_tasks;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_decision not in ('approved','rejected') then raise exception 'BAD_DECISION'; end if;
  update office_tasks set decision = p_decision, decision_note = nullif(trim(p_note), ''), decided_by = auth.uid(), decided_at = now(),
         status = case when p_decision = 'approved' then 'working' else 'rejected' end, updated_at = now()
   where id = p_id and is_active and status = 'needs_you'
  returning * into r;
  if r.id is null then raise exception 'NOT_WAITING'; end if;
  return r;
end $$;

create or replace function office_archive_task(p_id uuid)
returns office_tasks language plpgsql security definer set search_path = public as $$
declare r office_tasks;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  update office_tasks set is_active = false, updated_at = now() where id = p_id returning * into r;
  return r;
end $$;

revoke execute on function office_add_task(text, text, text) from public, anon;
revoke execute on function office_decide(uuid, text, text) from public, anon;
revoke execute on function office_archive_task(uuid) from public, anon;
grant execute on function office_add_task(text, text, text) to authenticated;
grant execute on function office_decide(uuid, text, text) to authenticated;
grant execute on function office_archive_task(uuid) to authenticated;

-- backups include the new tables
create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'cost_lines', 'office_tasks', 'office_reports', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;

select 'OFFICE_OK' as result;

-- ===== 0029_signatures.sql =====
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

-- ===== 0030_purchase_orders.sql =====
-- 0030: purchase orders page (owner request 2026/12/01, after the unified signature 0029).
--  * purchase_orders: one row per purchase order (company, supplier, cost center, invoice lines as jsonb, totals, status).
--    Statuses: draft -> approved -> paid. No delete: archive = is_active false. No bank data is stored here.
--  * po_create(): needs create or approve_maintenance. po_set_status(): approved needs approve_maintenance AND an active
--    'po_approver' signature (document_signatures, entity_type purchase_order); paid needs invoices permission or admin.
--  * Browser access: read with invoices or approve_maintenance; writes only through the functions.
-- No existing table, column or row changes (except the backup list). ASCII only. Safe to run more than once.
-- =====================================================================
create table if not exists purchase_orders (
  id            uuid primary key default gen_random_uuid(),
  po_seq        bigint generated by default as identity,
  po_no         text generated always as ('PO-' || lpad(po_seq::text, 6, '0')) stored,
  po_date       date not null default current_date,
  company       text not null check (company in ('fahad','rawa')),
  supplier_name text not null,
  supplier_desc text,
  supplier_vat  text,
  cost_center   text,
  lines         jsonb not null default '[]'::jsonb,
  subtotal      numeric(14,2) not null default 0,
  vat_total     numeric(14,2) not null default 0,
  total         numeric(14,2) not null default 0,
  amount_words  text,
  notes         text,
  status        text not null default 'draft' check (status in ('draft','approved','paid')),
  approved_by   uuid,
  approved_at   timestamptz,
  paid_by       uuid,
  paid_at       timestamptz,
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  is_active     boolean not null default true,
  constraint purchase_orders_lines_array check (jsonb_typeof(lines) = 'array')
);
create index if not exists purchase_orders_status_idx on purchase_orders(status, po_date desc);
alter table purchase_orders enable row level security;
revoke all on purchase_orders from anon, public;
revoke insert, update, delete, truncate, references, trigger on purchase_orders from authenticated;
grant select on purchase_orders to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'purchase_orders' and policyname = 'p_select') then
    create policy p_select on purchase_orders for select to authenticated using (has_perm('invoices') or has_perm_text('approve_maintenance'));
  end if;
end $$;

do $$ begin
  if not exists (select 1 from pg_trigger where tgname = 'audit' and tgrelid = 'purchase_orders'::regclass) then
    create trigger audit after insert or update or delete on purchase_orders for each row execute function trg_audit();
  end if;
end $$;

create or replace function po_create(p_company text, p_date date, p_supplier_name text, p_supplier_desc text, p_supplier_vat text,
                                     p_cost_center text, p_lines jsonb, p_amount_words text default null, p_notes text default null)
returns purchase_orders language plpgsql security definer set search_path = public as $$
declare r purchase_orders; l jsonb; st numeric := 0; vt numeric := 0; tt numeric := 0;
begin
  if not (is_admin() or has_perm('create') or has_perm_text('approve_maintenance')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_company not in ('fahad','rawa') then raise exception 'BAD_COMPANY'; end if;
  if coalesce(trim(p_supplier_name), '') = '' then raise exception 'SUPPLIER_REQUIRED'; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'LINES_REQUIRED'; end if;
  for l in select * from jsonb_array_elements(p_lines) loop
    if abs(coalesce((l->>'net')::numeric, 0) + coalesce((l->>'vat')::numeric, 0) - coalesce((l->>'total')::numeric, 0)) > 0.011 then
      raise exception 'LINE_TOTAL_MISMATCH: invoice %', coalesce(l->>'inv', '?');
    end if;
    st := st + coalesce((l->>'net')::numeric, 0); vt := vt + coalesce((l->>'vat')::numeric, 0); tt := tt + coalesce((l->>'total')::numeric, 0);
  end loop;
  insert into purchase_orders (po_date, company, supplier_name, supplier_desc, supplier_vat, cost_center, lines, subtotal, vat_total, total, amount_words, notes)
  values (coalesce(p_date, current_date), p_company, trim(p_supplier_name), nullif(trim(p_supplier_desc), ''), nullif(trim(p_supplier_vat), ''),
          nullif(trim(p_cost_center), ''), p_lines, round(st, 2), round(vt, 2), round(tt, 2), nullif(trim(p_amount_words), ''), nullif(trim(p_notes), ''))
  returning * into r;
  return r;
end $$;

create or replace function po_set_status(p_id uuid, p_status text)
returns purchase_orders language plpgsql security definer set search_path = public as $$
declare r purchase_orders;
begin
  select * into r from purchase_orders where id = p_id and is_active;
  if r.id is null then raise exception 'NOT_FOUND'; end if;
  if p_status = 'approved' then
    if not (is_admin() or has_perm_text('approve_maintenance')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
    if r.status <> 'draft' then raise exception 'BAD_TRANSITION'; end if;
    if not exists (select 1 from document_signatures where entity_type = 'purchase_order' and entity_id = r.id::text and role = 'po_approver' and is_active) then
      raise exception 'PO_NEEDS_SIGNATURE: the approver signature is required';
    end if;
    update purchase_orders set status = 'approved', approved_by = auth.uid(), approved_at = now(), updated_at = now() where id = p_id returning * into r;
  elsif p_status = 'paid' then
    if not (is_admin() or has_perm('invoices')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
    if r.status <> 'approved' then raise exception 'BAD_TRANSITION'; end if;
    update purchase_orders set status = 'paid', paid_by = auth.uid(), paid_at = now(), updated_at = now() where id = p_id returning * into r;
  else
    raise exception 'BAD_STATUS';
  end if;
  return r;
end $$;

create or replace function po_archive(p_id uuid)
returns purchase_orders language plpgsql security definer set search_path = public as $$
declare r purchase_orders;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  update purchase_orders set is_active = false, updated_at = now() where id = p_id returning * into r;
  return r;
end $$;

revoke execute on function po_create(text, date, text, text, text, text, jsonb, text, text) from public, anon;
revoke execute on function po_set_status(uuid, text) from public, anon;
revoke execute on function po_archive(uuid) from public, anon;
grant execute on function po_create(text, date, text, text, text, text, jsonb, text, text) to authenticated;
grant execute on function po_set_status(uuid, text) to authenticated;
grant execute on function po_archive(uuid) to authenticated;

create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'cost_lines', 'office_tasks', 'office_reports', 'document_signatures', 'purchase_orders', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;

select 'PURCHASE_ORDERS_OK' as result;

-- ===== 0031_performance.sql =====
-- 0031: performance only (Supabase performance advisor, 2026/12/13).
-- Adds missing indexes on foreign keys and makes three RLS policies evaluate auth.uid() once per query.
-- No data, columns, permissions or access rules change. Idempotent.

alter policy p_select on profiles
  using ((user_id = (select auth.uid())) or has_perm('manage_users'::app_permission));
alter policy p_select on user_permissions
  using ((user_id = (select auth.uid())) or has_perm('manage_users'::app_permission));
alter policy p_select_own on push_subscriptions
  using (user_id = (select auth.uid()));

create index if not exists accidents_driver_id_idx on public.accidents (driver_id);
create index if not exists accidents_owner_company_id_idx on public.accidents (owner_company_id);
create index if not exists accidents_payer_company_id_idx on public.accidents (payer_company_id);
create index if not exists accidents_site_id_idx on public.accidents (site_id);
create index if not exists authorizations_employee_id_idx on public.authorizations (employee_id);
create index if not exists delegates_merged_into_idx on public.delegates (merged_into);
create index if not exists employees_company_id_idx on public.employees (company_id);
create index if not exists employees_site_id_idx on public.employees (site_id);
create index if not exists food_supplies_company_id_idx on public.food_supplies (company_id);
create index if not exists food_supplies_payer_company_id_idx on public.food_supplies (payer_company_id);
create index if not exists handovers_company_id_idx on public.handovers (company_id);
create index if not exists handovers_from_employee_id_idx on public.handovers (from_employee_id);
create index if not exists handovers_site_id_idx on public.handovers (site_id);
create index if not exists handovers_to_employee_id_idx on public.handovers (to_employee_id);
create index if not exists housing_maintenance_company_id_idx on public.housing_maintenance (company_id);
create index if not exists housing_maintenance_payer_company_id_idx on public.housing_maintenance (payer_company_id);
create index if not exists maintenance_owner_company_id_idx on public.maintenance (owner_company_id);
create index if not exists maintenance_payer_company_id_idx on public.maintenance (payer_company_id);
create index if not exists maintenance_requests_company_id_idx on public.maintenance_requests (company_id);
create index if not exists maintenance_requests_driver_id_idx on public.maintenance_requests (driver_id);
create index if not exists maintenance_requests_maintenance_id_idx on public.maintenance_requests (maintenance_id);
create index if not exists maintenance_requests_site_id_idx on public.maintenance_requests (site_id);
create index if not exists maintenance_site_id_idx on public.maintenance (site_id);
create index if not exists oil_changes_owner_company_id_idx on public.oil_changes (owner_company_id);
create index if not exists oil_changes_payer_company_id_idx on public.oil_changes (payer_company_id);
create index if not exists oil_changes_site_id_idx on public.oil_changes (site_id);
create index if not exists site_history_site_id_idx on public.site_history (site_id);
create index if not exists sites_company_id_idx on public.sites (company_id);
create index if not exists vehicle_assignments_handover_id_idx on public.vehicle_assignments (handover_id);
create index if not exists vehicles_current_driver_id_idx on public.vehicles (current_driver_id);
create index if not exists vehicles_owner_company_id_idx on public.vehicles (owner_company_id);
create index if not exists vehicles_site_id_idx on public.vehicles (site_id);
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
-- 0033: custody invoice requests (owner request 2026/12/30: add a personal-custody invoice from the site).
-- Excel stays the source, so a site entry is only a REQUEST (pending) until the owner (admin) approves it.
--  * custody_invoice_requests: one row per request. Status pending -> approved | rejected. No delete: archive = is_active false.
--  * custody_request_add(): needs create. Date, invoice no, holder, project are required; blank text becomes 'unspecified' (Arabic) and the
--    UI warns. Plate is optional (only for car invoices).
--  * custody_request_decide(): admin only. Approve inserts ONE row into personal_custody (source_sheet = site sheet, own row numbers,
--    so it never collides with the Excel sheet rows and the Excel sync never touches it). Reject keeps the request.
--  * Browser access: read with view_sensitive (same as the custody page); writes only through the functions.
-- No existing table, column or row changes (except the backup list). ASCII only. Safe to run more than once.
-- =====================================================================
create table if not exists custody_invoice_requests (
  id            uuid primary key default gen_random_uuid(),
  req_seq       bigint generated by default as identity,
  req_no        text generated always as ('CI-' || lpad(req_seq::text, 6, '0')) stored,
  entry_date    date not null,
  invoice_no    text not null,
  holder        text not null,
  project       text not null,
  plate_text    text,
  description   text,
  movement_kind text not null default 'out' check (movement_kind in ('out','in')),
  amount        numeric(14,2) not null check (amount > 0),
  notes         text,
  status        text not null default 'pending' check (status in ('pending','approved','rejected')),
  decided_by    uuid,
  decided_at    timestamptz,
  decision_note text,
  custody_id    uuid,
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  is_active     boolean not null default true
);
create index if not exists custody_invoice_requests_status_idx on custody_invoice_requests(status, entry_date desc);
alter table custody_invoice_requests enable row level security;
revoke all on custody_invoice_requests from anon, public;
revoke insert, update, delete, truncate, references, trigger on custody_invoice_requests from authenticated;
grant select on custody_invoice_requests to authenticated;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'custody_invoice_requests' and policyname = 'p_select') then
    create policy p_select on custody_invoice_requests for select to authenticated using (has_perm('view_sensitive'));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_trigger where tgname = 'audit' and tgrelid = 'custody_invoice_requests'::regclass) then
    create trigger audit after insert or update or delete on custody_invoice_requests for each row execute function trg_audit();
  end if;
end $$;

create or replace function custody_request_add(p_date date, p_invoice_no text, p_holder text, p_project text, p_plate text,
                                               p_description text, p_amount numeric, p_kind text default 'out', p_notes text default null)
returns custody_invoice_requests language plpgsql security definer set search_path = public as $$
declare r custody_invoice_requests;
  unspec constant text := U&'\063A\064A\0631 \0645\062D\062F\062F';
begin
  if not (is_admin() or has_perm('create')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_date is null then raise exception 'DATE_REQUIRED'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'AMOUNT_REQUIRED'; end if;
  if coalesce(p_kind, 'out') not in ('out','in') then raise exception 'BAD_KIND'; end if;
  insert into custody_invoice_requests (entry_date, invoice_no, holder, project, plate_text, description, movement_kind, amount, notes)
  values (p_date, coalesce(nullif(trim(p_invoice_no), ''), unspec), coalesce(nullif(trim(p_holder), ''), unspec),
          coalesce(nullif(trim(p_project), ''), unspec), nullif(trim(p_plate), ''), nullif(trim(p_description), ''),
          coalesce(p_kind, 'out'), round(p_amount, 2), nullif(trim(p_notes), ''))
  returning * into r;
  return r;
end $$;

create or replace function custody_request_decide(p_id uuid, p_approve boolean, p_note text default null)
returns custody_invoice_requests language plpgsql security definer set search_path = public as $$
declare r custody_invoice_requests; cid uuid; nxt int;
  sheet constant text := U&'\0627\0644\0645\0648\0642\0639';
  mv_out constant text := U&'\0635\0631\0641';
  mv_in constant text := U&'\0627\0633\062A\0644\0627\0645 \0639\0647\062F\0629';
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  select * into r from custody_invoice_requests where id = p_id and is_active for update;
  if r.id is null then raise exception 'NOT_FOUND'; end if;
  if r.status <> 'pending' then raise exception 'BAD_TRANSITION'; end if;
  if p_approve then
    select coalesce(max(source_row), 0) + 1 into nxt from personal_custody where source_sheet = sheet;
    insert into personal_custody (source_sheet, source_row, entry_date, holder, project, plate_text, description, movement_type, amount, doc_no, notes)
    values (sheet, nxt, r.entry_date, r.holder, r.project, r.plate_text, r.description,
            case when r.movement_kind = 'in' then mv_in else mv_out end, r.amount, r.invoice_no, r.notes)
    returning id into cid;
    update custody_invoice_requests set status = 'approved', decided_by = auth.uid(), decided_at = now(), decision_note = nullif(trim(p_note), ''),
      custody_id = cid, updated_at = now() where id = p_id returning * into r;
  else
    update custody_invoice_requests set status = 'rejected', decided_by = auth.uid(), decided_at = now(), decision_note = nullif(trim(p_note), ''),
      updated_at = now() where id = p_id returning * into r;
  end if;
  return r;
end $$;

create or replace function custody_request_archive(p_id uuid)
returns custody_invoice_requests language plpgsql security definer set search_path = public as $$
declare r custody_invoice_requests;
begin
  if not is_admin() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  update custody_invoice_requests set is_active = false, updated_at = now() where id = p_id and status <> 'approved' returning * into r;
  if r.id is null then raise exception 'NOT_FOUND'; end if;
  return r;
end $$;

revoke execute on function custody_request_add(date, text, text, text, text, text, numeric, text, text) from public, anon;
revoke execute on function custody_request_decide(uuid, boolean, text) from public, anon;
revoke execute on function custody_request_archive(uuid) from public, anon;
grant execute on function custody_request_add(date, text, text, text, text, text, numeric, text, text) to authenticated;
grant execute on function custody_request_decide(uuid, boolean, text) to authenticated;
grant execute on function custody_request_archive(uuid) to authenticated;

create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'cost_lines', 'office_tasks', 'office_reports', 'document_signatures', 'purchase_orders',
               'custody_invoice_requests', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;

select 'CUSTODY_REQUESTS_OK' as result;

-- =====================================================================
-- 0034: live Excel sync for personal custody (owner request 2026/12/31, approved "موافق" on the card).
--  * sync_personal_custody(p_rows jsonb, p_sheets text[], p_dry boolean): upserts rows of sheet "عهدة_شخصية" into personal_custody,
--    key = (source_sheet, source_row) where source_row = the "م" number of the Excel row (same numbering the table already has).
--    New rows are inserted, changed rows updated, rows gone from Excel are ARCHIVED (is_active=false), never deleted.
--    A vehicle link (vehicle_id) that exists is never removed; a plate that matches exactly one vehicle sets it.
--    Only rows up to the highest Excel number can be archived (rows added later in the site/DB stay). Archiving is skipped (and reported) if the file has fewer than half of the active Excel rows (protects against a broken/partial file).
--    Rows added from the site (other source_sheet values) are never touched.
--  * p_dry = true returns the counts only and writes nothing.
-- No existing table, column or row is changed. ASCII only. Safe to run more than once.
-- =====================================================================
create or replace function sync_personal_custody(p_rows jsonb, p_sheets text[] default null, p_dry boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; v_old personal_custody; v_id uuid; v_digits text; v_cnt int; v_sheet text := 'عهدة_شخصية';
  n_new int := 0; n_upd int := 0; n_same int := 0; n_arch int := 0; n_back int := 0; v_active int; v_in int; v_skip boolean := false;
  v_date date; v_amt numeric; v_changed boolean; v_max int := 0;
begin
  if auth.uid() is not null and not (has_perm('import') or has_perm('edit')) then raise exception 'not allowed'; end if;
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    v_digits := regexp_replace(coalesce(r->>'plate', ''), '\D', '', 'g');
    v_id := null;
    if v_digits <> '' then
      select count(*), min(id::text)::uuid into v_cnt, v_id from vehicles
       where deleted_at is null and regexp_replace(coalesce(plate_no, ''), '\D', '', 'g') = v_digits;
      if v_cnt <> 1 then v_id := null; end if;
    end if;
    v_date := nullif(r->>'date', '')::date; v_amt := coalesce(nullif(r->>'amount', '')::numeric, 0);
    select * into v_old from personal_custody where source_sheet = v_sheet and source_row = (r->>'source_row')::int;
    if not found then
      if not p_dry then
        insert into personal_custody (source_sheet, source_row, seq_no, custody_no, entry_date, holder, project, plate_text, vehicle_id,
          description, movement_type, amount, doc_no, registered, notes, balance_after)
        values (v_sheet, (r->>'source_row')::int, (r->>'source_row')::int, nullif(r->>'custody_no', '')::int, v_date, r->>'holder', r->>'project',
          r->>'plate', v_id, r->>'description', r->>'movement_type', v_amt, r->>'doc_no', r->>'registered', r->>'notes',
          nullif(r->>'balance', '')::numeric);
      end if;
      n_new := n_new + 1;
    else
      v_changed := (v_old.custody_no, v_old.entry_date, v_old.holder, v_old.project, v_old.plate_text, v_old.description, v_old.movement_type,
                    v_old.amount, v_old.doc_no, v_old.registered, v_old.notes)
        is distinct from (nullif(r->>'custody_no', '')::int, v_date, r->>'holder', r->>'project', r->>'plate', r->>'description',
                          r->>'movement_type', v_amt, r->>'doc_no', r->>'registered', r->>'notes');
      if v_changed or not v_old.is_active or (v_id is not null and v_old.vehicle_id is distinct from v_id) then
        if not v_old.is_active then n_back := n_back + 1; end if;
        if not p_dry then
          update personal_custody set custody_no = nullif(r->>'custody_no', '')::int, entry_date = v_date, holder = r->>'holder', project = r->>'project',
            plate_text = r->>'plate', vehicle_id = coalesce(v_id, vehicle_id), description = r->>'description', movement_type = r->>'movement_type',
            amount = v_amt, doc_no = r->>'doc_no', registered = r->>'registered', notes = r->>'notes',
            balance_after = nullif(r->>'balance', '')::numeric, is_active = true, updated_at = now()
           where id = v_old.id;
        end if;
        n_upd := n_upd + 1;
      else
        n_same := n_same + 1;
      end if;
    end if;
  end loop;
  if p_sheets is not null and v_sheet = any(p_sheets) then
    select count(*) into v_active from personal_custody where source_sheet = v_sheet and is_active;
    v_in := jsonb_array_length(coalesce(p_rows, '[]'::jsonb));
    select coalesce(max((x->>'source_row')::int), 0) into v_max from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) x;
    if v_in * 2 < v_active then
      v_skip := true;   -- the file looks partial: nothing is archived
    elsif not p_dry then
      update personal_custody c set is_active = false, updated_at = now()
       where c.is_active and c.source_sheet = v_sheet
         and c.source_row <= v_max
         and not exists (select 1 from jsonb_array_elements(p_rows) x where (x->>'source_row')::int = c.source_row);
      get diagnostics n_arch = row_count;
    else
      select count(*) into n_arch from personal_custody c where c.is_active and c.source_sheet = v_sheet and c.source_row <= v_max
         and not exists (select 1 from jsonb_array_elements(p_rows) x where (x->>'source_row')::int = c.source_row);
    end if;
  end if;
  return jsonb_build_object('new', n_new, 'updated', n_upd, 'unchanged', n_same, 'archived', n_arch, 'restored', n_back,
                            'archive_skipped_partial_file', v_skip, 'dry', p_dry);
end $$;
revoke execute on function sync_personal_custody(jsonb, text[], boolean) from public, anon;
grant execute on function sync_personal_custody(jsonb, text[], boolean) to authenticated;
select 'SYNC_CUSTODY_OK' as result;

-- ===== 0035_warehouse_phase1.sql =====
-- 0035: warehouse system, phase 1 (owner request 2026/12/30): warehouses, storage locations (tree), items, barcodes.
--  * wh_warehouses (company + site link), wh_locations (tree: warehouse > section > shelf, barcode per location),
--    wh_categories (editable list), wh_items (barcode per item, min/reorder qty, optional purchase price).
--  * No stock quantities and no movements yet (phase 2). No delete: archive = is_active false with a reason.
--  * Browser access: read with view; writes only through wh_* functions (admin or edit permission).
--  * Barcodes: location = <warehouse code>-<location code> (e.g. WH-001-A1); item = supplier barcode or IT-000001.
--    A supplier barcode can never start with WH- so a scan is always unambiguous.
-- No existing table, column or row changes (except the backup list). ASCII only. Safe to run more than once.
-- =====================================================================
create table if not exists wh_warehouses (
  id          uuid primary key default gen_random_uuid(),
  wh_seq      bigint generated by default as identity,
  code        text generated always as ('WH-' || lpad(wh_seq::text, 3, '0')) stored,
  name        text not null,
  company_id  uuid references companies(id),
  site_id     uuid references sites(id),
  address     text,
  lat         numeric(9,6),
  lng         numeric(9,6),
  notes       text,
  is_active   boolean not null default true,
  archive_reason text,
  created_by  uuid default auth.uid(),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint wh_warehouses_name_unique unique (name),
  constraint wh_warehouses_code_unique unique (code),
  constraint wh_warehouses_lat check (lat is null or lat between -90 and 90),
  constraint wh_warehouses_lng check (lng is null or lng between -180 and 180)
);

create table if not exists wh_locations (
  id            uuid primary key default gen_random_uuid(),
  warehouse_id  uuid not null references wh_warehouses(id),
  parent_id     uuid references wh_locations(id),
  code          text not null,
  barcode       text not null,
  name          text not null,
  loc_type      text not null default 'section' check (loc_type in ('section','shelf','container','quarantine','damaged')),
  is_structural boolean not null default false,
  exclude_from_available boolean not null default false,
  count_every_days integer check (count_every_days is null or count_every_days between 1 and 3650),
  last_counted_at timestamptz,
  notes         text,
  is_active     boolean not null default true,
  archive_reason text,
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint wh_locations_code_fmt check (code ~ '^[A-Z0-9][A-Z0-9-]{0,19}$'),
  constraint wh_locations_barcode_unique unique (barcode),
  constraint wh_locations_code_unique unique (warehouse_id, code)
);
create index if not exists wh_locations_wh_idx on wh_locations(warehouse_id);
create index if not exists wh_locations_parent_idx on wh_locations(parent_id);

create table if not exists wh_categories (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  constraint wh_categories_name_unique unique (name)
);

create table if not exists wh_items (
  id          uuid primary key default gen_random_uuid(),
  item_seq    bigint generated by default as identity,
  item_no     text generated always as ('IT-' || lpad(item_seq::text, 6, '0')) stored,
  barcode     text not null,
  name        text not null,
  category_id uuid references wh_categories(id),
  unit        text not null default 'unit',
  min_qty     numeric(14,3) not null default 0 check (min_qty >= 0),
  reorder_qty numeric(14,3) not null default 0 check (reorder_qty >= 0),
  track_batch  boolean not null default false,
  track_expiry boolean not null default false,
  last_cost   numeric(14,2) check (last_cost is null or last_cost >= 0),
  notes       text,
  is_active   boolean not null default true,
  archive_reason text,
  created_by  uuid default auth.uid(),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint wh_items_item_no_unique unique (item_no),
  constraint wh_items_barcode_unique unique (barcode),
  constraint wh_items_barcode_not_wh check (barcode not like 'WH-%')
);
create index if not exists wh_items_cat_idx on wh_items(category_id);

-- read-only for the browser; every write goes through the functions below
do $$ declare t text; begin
  foreach t in array array['wh_warehouses','wh_locations','wh_categories','wh_items'] loop
    execute format('alter table %I enable row level security', t);
    execute format('revoke all on %I from anon, public', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on %I from authenticated', t);
    execute format('grant select on %I to authenticated', t);
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = 'p_select') then
      execute format('create policy p_select on %I for select to authenticated using (has_perm(''view''))', t);
    end if;
    if not exists (select 1 from pg_trigger where tgname = 'audit' and tgrelid = to_regclass('public.' || t)) then
      execute format('create trigger audit after insert or update or delete on %I for each row execute function trg_audit()', t);
    end if;
  end loop;
end $$;

-- starting categories (editable from the page; added only when the list is empty)
insert into wh_categories (name)
select v.n from (values
    (U&'\063A\0630\0627\0621 \0648\0623\0639\0644\0627\0641'),
    (U&'\0642\0637\0639 \063A\064A\0627\0631'),
    (U&'\0639\062F\062F \0648\0623\062F\0648\0627\062A')
  ) as v(n)
where not exists (select 1 from wh_categories);

create or replace function _wh_can_write() returns boolean language sql stable security definer set search_path = public as $$
  select is_admin() or has_perm('edit')
$$;

create or replace function wh_warehouse_save(p_id uuid, p_name text, p_company_id uuid, p_site_id uuid, p_address text,
                                             p_lat numeric, p_lng numeric, p_notes text)
returns wh_warehouses language plpgsql security definer set search_path = public as $$
declare r wh_warehouses;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'NAME_REQUIRED'; end if;
  if p_company_id is null or not exists (select 1 from companies where id = p_company_id and is_active) then raise exception 'COMPANY_REQUIRED'; end if;
  if p_site_id is not null and not exists (select 1 from sites where id = p_site_id and is_active and company_id = p_company_id) then raise exception 'SITE_NOT_IN_COMPANY'; end if;
  if p_id is null then
    insert into wh_warehouses (name, company_id, site_id, address, lat, lng, notes)
    values (trim(p_name), p_company_id, p_site_id, nullif(trim(p_address), ''), p_lat, p_lng, nullif(trim(p_notes), ''))
    returning * into r;
  else
    update wh_warehouses set name = trim(p_name), company_id = p_company_id, site_id = p_site_id, address = nullif(trim(p_address), ''),
           lat = p_lat, lng = p_lng, notes = nullif(trim(p_notes), ''), updated_at = now()
     where id = p_id and is_active returning * into r;
    if r.id is null then raise exception 'NOT_FOUND'; end if;
  end if;
  return r;
exception when unique_violation then raise exception 'NAME_EXISTS';
end $$;

create or replace function wh_location_save(p_id uuid, p_warehouse_id uuid, p_parent_id uuid, p_code text, p_name text, p_loc_type text,
                                            p_structural boolean, p_exclude boolean, p_count_days integer, p_notes text)
returns wh_locations language plpgsql security definer set search_path = public as $$
declare r wh_locations; w wh_warehouses; par wh_locations; c text := upper(trim(coalesce(p_code, '')));
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'NAME_REQUIRED'; end if;
  if c !~ '^[A-Z0-9][A-Z0-9-]{0,19}$' then raise exception 'BAD_CODE'; end if;
  if p_id is null then
    select * into w from wh_warehouses where id = p_warehouse_id and is_active;
    if w.id is null then raise exception 'WAREHOUSE_NOT_FOUND'; end if;
    if p_parent_id is not null then
      select * into par from wh_locations where id = p_parent_id and is_active;
      if par.id is null or par.warehouse_id <> w.id then raise exception 'BAD_PARENT'; end if;
    end if;
    insert into wh_locations (warehouse_id, parent_id, code, barcode, name, loc_type, is_structural, exclude_from_available, count_every_days, notes)
    values (w.id, p_parent_id, c, w.code || '-' || c, trim(p_name), coalesce(p_loc_type, 'section'), coalesce(p_structural, false),
            coalesce(p_exclude, false), p_count_days, nullif(trim(p_notes), ''))
    returning * into r;
  else
    -- the code, barcode, warehouse and parent never change after creation (a printed label must stay valid)
    update wh_locations set name = trim(p_name), loc_type = coalesce(p_loc_type, loc_type), is_structural = coalesce(p_structural, is_structural),
           exclude_from_available = coalesce(p_exclude, exclude_from_available), count_every_days = p_count_days,
           notes = nullif(trim(p_notes), ''), updated_at = now()
     where id = p_id and is_active returning * into r;
    if r.id is null then raise exception 'NOT_FOUND'; end if;
  end if;
  return r;
exception when unique_violation then raise exception 'CODE_EXISTS';
end $$;

create or replace function wh_category_save(p_id uuid, p_name text)
returns wh_categories language plpgsql security definer set search_path = public as $$
declare r wh_categories;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'NAME_REQUIRED'; end if;
  if p_id is null then insert into wh_categories (name) values (trim(p_name)) returning * into r;
  else update wh_categories set name = trim(p_name) where id = p_id and is_active returning * into r;
       if r.id is null then raise exception 'NOT_FOUND'; end if; end if;
  return r;
exception when unique_violation then raise exception 'NAME_EXISTS';
end $$;

create or replace function wh_item_save(p_id uuid, p_name text, p_barcode text, p_category_id uuid, p_unit text, p_min_qty numeric,
                                        p_reorder_qty numeric, p_track_batch boolean, p_track_expiry boolean, p_last_cost numeric, p_notes text)
returns wh_items language plpgsql security definer set search_path = public as $$
declare r wh_items; b text := nullif(upper(trim(coalesce(p_barcode, ''))), '');
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'NAME_REQUIRED'; end if;
  if b is not null and b like 'WH-%' then raise exception 'BAD_BARCODE'; end if;
  if p_id is null then
    insert into wh_items (barcode, name, category_id, unit, min_qty, reorder_qty, track_batch, track_expiry, last_cost, notes)
    values ('PENDING-' || gen_random_uuid()::text, trim(p_name), p_category_id, coalesce(nullif(trim(p_unit), ''), 'unit'),
            coalesce(p_min_qty, 0), coalesce(p_reorder_qty, 0), coalesce(p_track_batch, false), coalesce(p_track_expiry, false), p_last_cost, nullif(trim(p_notes), ''))
    returning * into r;
    update wh_items set barcode = coalesce(b, r.item_no) where id = r.id returning * into r;
  else
    -- the barcode of an item is fixed after creation (printed labels stay valid); changing it needs a new item
    update wh_items set name = trim(p_name), category_id = p_category_id, unit = coalesce(nullif(trim(p_unit), ''), unit),
           min_qty = coalesce(p_min_qty, min_qty), reorder_qty = coalesce(p_reorder_qty, reorder_qty),
           track_batch = coalesce(p_track_batch, track_batch), track_expiry = coalesce(p_track_expiry, track_expiry),
           last_cost = p_last_cost, notes = nullif(trim(p_notes), ''), updated_at = now()
     where id = p_id and is_active returning * into r;
    if r.id is null then raise exception 'NOT_FOUND'; end if;
  end if;
  return r;
exception when unique_violation then raise exception 'BARCODE_EXISTS';
end $$;

-- archive (never delete): needs a reason; a warehouse or location with active children cannot be archived
create or replace function wh_archive(p_kind text, p_id uuid, p_reason text, p_restore boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if not p_restore and coalesce(trim(p_reason), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  if p_kind = 'warehouse' then
    if not p_restore and exists (select 1 from wh_locations where warehouse_id = p_id and is_active) then raise exception 'HAS_ACTIVE_CHILDREN'; end if;
    update wh_warehouses set is_active = p_restore, archive_reason = case when p_restore then null else trim(p_reason) end, updated_at = now() where id = p_id;
  elsif p_kind = 'location' then
    if not p_restore and exists (select 1 from wh_locations where parent_id = p_id and is_active) then raise exception 'HAS_ACTIVE_CHILDREN'; end if;
    if p_restore and exists (select 1 from wh_locations l join wh_warehouses w on w.id = l.warehouse_id where l.id = p_id and not w.is_active) then raise exception 'PARENT_ARCHIVED'; end if;
    update wh_locations set is_active = p_restore, archive_reason = case when p_restore then null else trim(p_reason) end, updated_at = now() where id = p_id;
  elsif p_kind = 'item' then
    update wh_items set is_active = p_restore, archive_reason = case when p_restore then null else trim(p_reason) end, updated_at = now() where id = p_id;
  elsif p_kind = 'category' then
    update wh_categories set is_active = p_restore where id = p_id;
  else raise exception 'BAD_KIND'; end if;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'NOT_FOUND'; end if;
  return jsonb_build_object('kind', p_kind, 'id', p_id, 'is_active', p_restore);
end $$;

revoke execute on function _wh_can_write() from public, anon;
revoke execute on function wh_warehouse_save(uuid, text, uuid, uuid, text, numeric, numeric, text) from public, anon;
revoke execute on function wh_location_save(uuid, uuid, uuid, text, text, text, boolean, boolean, integer, text) from public, anon;
revoke execute on function wh_category_save(uuid, text) from public, anon;
revoke execute on function wh_item_save(uuid, text, text, uuid, text, numeric, numeric, boolean, boolean, numeric, text) from public, anon;
revoke execute on function wh_archive(text, uuid, text, boolean) from public, anon;
grant execute on function wh_warehouse_save(uuid, text, uuid, uuid, text, numeric, numeric, text) to authenticated;
grant execute on function wh_location_save(uuid, uuid, uuid, text, text, text, boolean, boolean, integer, text) to authenticated;
grant execute on function wh_category_save(uuid, text) to authenticated;
grant execute on function wh_item_save(uuid, text, text, uuid, text, numeric, numeric, boolean, boolean, numeric, text) to authenticated;
grant execute on function wh_archive(text, uuid, text, boolean) to authenticated;

create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'cost_lines', 'office_tasks', 'office_reports', 'document_signatures', 'purchase_orders', 'custody_invoice_requests',
               'wh_warehouses', 'wh_locations', 'wh_categories', 'wh_items', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;

select 'WAREHOUSE_PHASE1_OK' as result;

-- ===== 0036_warehouse_ledger.sql =====
-- 0036: warehouse system, stock ledger (owner request 2026/12/30, after 0035).
--  * wh_batches (batch code + expiry), wh_stock (balance per location/item/batch, never below zero: CHECK qty >= 0),
--    wh_movements = THE LEDGER: append only (no update, no delete, no truncate, even for the admin). A mistake is fixed
--    by wh_reverse() which writes an opposite movement that points to the original; it never edits it.
--  * All quantity changes go through _wh_post() (one transaction: lock + check balance + write balance + write ledger).
--    Browser access is read only; writes only through wh_* functions.
--  * wh_verify() recomputes every balance from the ledger and lists any difference (must be empty).
--  * Idempotency key: a retried request (bad network on the farm) never posts twice.
-- No existing table, column or row changes (except the backup list). ASCII only. Safe to run more than once.
-- =====================================================================
create or replace function _wh_secure_table(t text) returns void language plpgsql as $$
begin
  execute format('alter table %I enable row level security', t);
  execute format('revoke all on %I from anon, public', t);
  execute format('revoke insert, update, delete, truncate, references, trigger on %I from authenticated', t);
  execute format('grant select on %I to authenticated', t);
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = 'p_select') then
    execute format('create policy p_select on %I for select to authenticated using (has_perm(''view''))', t);
  end if;
  if not exists (select 1 from pg_trigger where tgname = 'audit' and tgrelid = to_regclass('public.' || t)) then
    execute format('create trigger audit after insert or update or delete on %I for each row execute function trg_audit()', t);
  end if;
end $$;
revoke execute on function _wh_secure_table(text) from public, anon, authenticated;

create table if not exists wh_batches (
  id          uuid primary key default gen_random_uuid(),
  item_id     uuid not null references wh_items(id),
  batch_code  text not null,
  expiry_date date,
  created_by  uuid default auth.uid(),
  created_at  timestamptz not null default now(),
  constraint wh_batches_unique unique (item_id, batch_code)
);
create index if not exists wh_batches_item_idx on wh_batches(item_id);

create table if not exists wh_stock (
  location_id uuid not null references wh_locations(id),
  item_id     uuid not null references wh_items(id),
  batch_id    uuid references wh_batches(id),
  batch_key   uuid generated always as (coalesce(batch_id, '00000000-0000-0000-0000-000000000000'::uuid)) stored,
  qty         numeric(14,3) not null check (qty >= 0),
  updated_at  timestamptz not null default now(),
  primary key (location_id, item_id, batch_key)
);
create index if not exists wh_stock_item_idx on wh_stock(item_id);

create table if not exists wh_movements (
  id          uuid primary key default gen_random_uuid(),
  seq         bigint generated by default as identity,
  at          timestamptz not null default now(),
  mv_type     text not null check (mv_type in ('receipt','issue','transfer','adjust_in','adjust_out','reversal')),
  item_id     uuid not null references wh_items(id),
  batch_id    uuid references wh_batches(id),
  from_location_id uuid references wh_locations(id),
  to_location_id   uuid references wh_locations(id),
  qty         numeric(14,3) not null check (qty > 0),
  unit_cost   numeric(14,2) check (unit_cost is null or unit_cost >= 0),
  reason      text,
  ref_type    text,
  ref_id      uuid,
  vehicle_id  uuid,
  site_id     uuid,
  reverses_id uuid references wh_movements(id),
  idem_key    text,
  actor_id    uuid default auth.uid(),
  constraint wh_mv_shape check (
    (mv_type = 'receipt'    and to_location_id is not null and from_location_id is null) or
    (mv_type = 'issue'      and from_location_id is not null and to_location_id is null) or
    (mv_type = 'transfer'   and from_location_id is not null and to_location_id is not null and from_location_id <> to_location_id) or
    (mv_type = 'adjust_in'  and to_location_id is not null and from_location_id is null) or
    (mv_type = 'adjust_out' and from_location_id is not null and to_location_id is null) or
    (mv_type = 'reversal'   and (from_location_id is not null or to_location_id is not null) and reverses_id is not null))
);
create unique index if not exists wh_movements_reverses_uq on wh_movements(reverses_id) where reverses_id is not null;
create unique index if not exists wh_movements_idem_uq on wh_movements(idem_key) where idem_key is not null;
create index if not exists wh_movements_item_idx on wh_movements(item_id, at desc);
create index if not exists wh_movements_from_idx on wh_movements(from_location_id);
create index if not exists wh_movements_to_idx on wh_movements(to_location_id);
create index if not exists wh_movements_ref_idx on wh_movements(ref_type, ref_id);

create or replace function _wh_immutable() returns trigger language plpgsql as $$
begin
  raise exception 'LEDGER_IMMUTABLE: movements cannot be changed or deleted; post a reversal instead';
end $$;
do $$ begin
  if not exists (select 1 from pg_trigger where tgname = 'wh_mv_immutable' and tgrelid = 'wh_movements'::regclass) then
    create trigger wh_mv_immutable before update or delete on wh_movements for each row execute function _wh_immutable();
  end if;
  if not exists (select 1 from pg_trigger where tgname = 'wh_mv_no_truncate' and tgrelid = 'wh_movements'::regclass) then
    create trigger wh_mv_no_truncate before truncate on wh_movements for each statement execute function _wh_immutable();
  end if;
end $$;

select _wh_secure_table('wh_batches');
select _wh_secure_table('wh_stock');
select _wh_secure_table('wh_movements');

-- a location that is inside an open stocktake is frozen (count 0036 adds wh_counts; this reads it only when it exists)
create or replace function _wh_frozen(p_location uuid) returns boolean language plpgsql stable security definer set search_path = public as $$
declare r boolean := false;
begin
  if to_regclass('public.wh_counts') is null then return false; end if;
  execute 'select exists (select 1 from wh_counts c where c.status in (''open'',''review'') and $1 = any(c.location_ids))' into r using p_location;
  return coalesce(r, false);
end $$;

create or replace function _wh_post(p_type text, p_item uuid, p_batch uuid, p_from uuid, p_to uuid, p_qty numeric, p_cost numeric,
                                    p_reason text, p_ref_type text, p_ref_id uuid, p_vehicle uuid, p_site uuid, p_key text,
                                    p_count uuid default null, p_reverses uuid default null)
returns wh_movements language plpgsql security definer set search_path = public as $$
declare it wh_items; lf wh_locations; lt wh_locations; bt wh_batches; m wh_movements; bk uuid; rev boolean := p_reverses is not null;
begin
  if p_key is not null then
    select * into m from wh_movements where idem_key = p_key;
    if found then return m; end if;
  end if;
  if p_qty is null or p_qty <= 0 then raise exception 'BAD_QTY'; end if;
  select * into it from wh_items where id = p_item;
  if it.id is null or (not it.is_active and not rev) then raise exception 'ITEM_NOT_FOUND'; end if;
  if p_from is not null then
    select * into lf from wh_locations where id = p_from;
    if lf.id is null then raise exception 'BAD_LOCATION'; end if;
    if not lf.is_active and not rev then raise exception 'LOCATION_ARCHIVED'; end if;
    if p_count is null and _wh_frozen(p_from) then raise exception 'LOCATION_FROZEN: stocktake in progress'; end if;
  end if;
  if p_to is not null then
    select * into lt from wh_locations where id = p_to;
    if lt.id is null then raise exception 'BAD_LOCATION'; end if;
    if not rev and (not lt.is_active or lt.is_structural) then raise exception 'LOCATION_NOT_STORABLE'; end if;
    if p_count is null and _wh_frozen(p_to) then raise exception 'LOCATION_FROZEN: stocktake in progress'; end if;
  end if;
  if p_batch is null and it.track_batch then raise exception 'BATCH_REQUIRED'; end if;
  if p_batch is not null then
    select * into bt from wh_batches where id = p_batch;
    if bt.id is null or bt.item_id <> it.id then raise exception 'BAD_BATCH'; end if;
    if it.track_expiry and bt.expiry_date is null then raise exception 'EXPIRY_REQUIRED'; end if;
  end if;
  bk := coalesce(p_batch, '00000000-0000-0000-0000-000000000000'::uuid);
  if p_from is not null then
    update wh_stock set qty = qty - p_qty, updated_at = now()
     where location_id = p_from and item_id = p_item and batch_key = bk and qty >= p_qty;
    if not found then raise exception 'INSUFFICIENT_STOCK'; end if;
  end if;
  if p_to is not null then
    insert into wh_stock (location_id, item_id, batch_id, qty) values (p_to, p_item, p_batch, p_qty)
    on conflict (location_id, item_id, batch_key) do update set qty = wh_stock.qty + excluded.qty, updated_at = now();
  end if;
  insert into wh_movements (mv_type, item_id, batch_id, from_location_id, to_location_id, qty, unit_cost, reason, ref_type, ref_id,
                            vehicle_id, site_id, reverses_id, idem_key)
  values (p_type, p_item, p_batch, p_from, p_to, p_qty, p_cost, nullif(trim(p_reason), ''), p_ref_type, p_ref_id, p_vehicle, p_site, p_reverses, p_key)
  returning * into m;
  return m;
end $$;
revoke execute on function _wh_post(text, uuid, uuid, uuid, uuid, numeric, numeric, text, text, uuid, uuid, uuid, text, uuid, uuid) from public, anon, authenticated;
revoke execute on function _wh_frozen(uuid) from public, anon;
grant execute on function _wh_frozen(uuid) to authenticated;

create or replace function wh_batch_save(p_item uuid, p_code text, p_expiry date)
returns wh_batches language plpgsql security definer set search_path = public as $$
declare r wh_batches; c text := nullif(trim(coalesce(p_code, '')), '');
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if c is null then raise exception 'BATCH_CODE_REQUIRED'; end if;
  select * into r from wh_batches where item_id = p_item and batch_code = c;
  if r.id is not null then
    if r.expiry_date is distinct from p_expiry and p_expiry is not null then raise exception 'EXPIRY_MISMATCH'; end if;
    return r;
  end if;
  if not exists (select 1 from wh_items where id = p_item and is_active) then raise exception 'ITEM_NOT_FOUND'; end if;
  insert into wh_batches (item_id, batch_code, expiry_date) values (p_item, c, p_expiry) returning * into r;
  return r;
end $$;

-- receipt / issue / transfer by the warehouse keeper (admin or edit); manual adjustments need approval rights + a reason
create or replace function wh_move(p_type text, p_item uuid, p_batch uuid, p_from uuid, p_to uuid, p_qty numeric, p_cost numeric,
                                   p_reason text, p_vehicle uuid default null, p_site uuid default null, p_key text default null)
returns wh_movements language plpgsql security definer set search_path = public as $$
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_type not in ('receipt','issue','transfer','adjust_in','adjust_out') then raise exception 'BAD_TYPE'; end if;
  if p_type in ('adjust_in','adjust_out') then
    if not (is_admin() or has_perm_text('approve_maintenance')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
    if coalesce(trim(p_reason), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  end if;
  return _wh_post(p_type, p_item, p_batch, p_from, p_to, p_qty, p_cost, p_reason, null, null, p_vehicle, p_site, p_key);
end $$;

create or replace function wh_reverse(p_id uuid, p_reason text, p_key text default null)
returns wh_movements language plpgsql security definer set search_path = public as $$
declare o wh_movements;
begin
  if not (is_admin() or has_perm_text('approve_maintenance')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  select * into o from wh_movements where id = p_id;
  if o.id is null then raise exception 'NOT_FOUND'; end if;
  if o.mv_type = 'reversal' then raise exception 'CANNOT_REVERSE_A_REVERSAL'; end if;
  if o.ref_type is not null then raise exception 'USE_DOCUMENT_REVERSAL: this movement belongs to a request or a stocktake'; end if;
  if exists (select 1 from wh_movements where reverses_id = o.id) then raise exception 'ALREADY_REVERSED'; end if;
  return _wh_post('reversal', o.item_id, o.batch_id, o.to_location_id, o.from_location_id, o.qty, o.unit_cost, p_reason, 'reversal', o.id,
                  o.vehicle_id, o.site_id, p_key, null, o.id);
end $$;

-- recompute every balance from the ledger; the result must be empty
create or replace function wh_verify()
returns table (loc_id uuid, itm_id uuid, bat_id uuid, stock_qty numeric, ledger_qty numeric)
language plpgsql security definer set search_path = public as $$
begin
  if not (is_admin() or has_perm('view')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  return query
  with led as (
    select x.loc, x.itm, x.bat, sum(x.q) as q from (
      select to_location_id as loc, item_id as itm, batch_id as bat, qty as q from wh_movements where to_location_id is not null
      union all
      select from_location_id, item_id, batch_id, -qty from wh_movements where from_location_id is not null) x
    group by x.loc, x.itm, x.bat),
  stk as (select s.location_id as loc, s.item_id as itm, s.batch_id as bat, s.qty as q from wh_stock s)
  select coalesce(stk.loc, led.loc), coalesce(stk.itm, led.itm), coalesce(stk.bat, led.bat), coalesce(stk.q, 0), coalesce(led.q, 0)
    from stk full join led on stk.loc = led.loc and stk.itm = led.itm and stk.bat is not distinct from led.bat
   where coalesce(stk.q, 0) <> coalesce(led.q, 0);
end $$;

create or replace view v_wh_balance with (security_invoker = true) as
  select s.location_id, l.warehouse_id, l.code as location_code, l.name as location_name, l.exclude_from_available,
         s.item_id, i.item_no, i.name as item_name, i.unit, s.batch_id, b.batch_code, b.expiry_date, s.qty
    from wh_stock s join wh_locations l on l.id = s.location_id join wh_items i on i.id = s.item_id left join wh_batches b on b.id = s.batch_id
   where s.qty > 0;
create or replace view v_wh_item_totals with (security_invoker = true) as
  select i.id as item_id, i.item_no, i.name, i.unit, i.min_qty, i.reorder_qty, i.category_id,
         coalesce(sum(s.qty), 0) as total_qty,
         coalesce(sum(s.qty) filter (where not l.exclude_from_available), 0) as available_qty
    from wh_items i left join wh_stock s on s.item_id = i.id left join wh_locations l on l.id = s.location_id
   where i.is_active group by i.id;
grant select on v_wh_balance, v_wh_item_totals to authenticated;

revoke execute on function wh_batch_save(uuid, text, date) from public, anon;
revoke execute on function wh_move(text, uuid, uuid, uuid, uuid, numeric, numeric, text, uuid, uuid, text) from public, anon;
revoke execute on function wh_reverse(uuid, text, text) from public, anon;
revoke execute on function wh_verify() from public, anon;
grant execute on function wh_batch_save(uuid, text, date) to authenticated;
grant execute on function wh_move(text, uuid, uuid, uuid, uuid, numeric, numeric, text, uuid, uuid, text) to authenticated;
grant execute on function wh_reverse(uuid, text, text) to authenticated;
grant execute on function wh_verify() to authenticated;

create or replace function backup_table_list() returns text[] language sql immutable as $$
  select array['companies', 'sites', 'site_history', 'app_settings', 'profiles', 'user_permissions', 'employees', 'employee_private',
               'delegates', 'delegate_private',
               'vehicles', 'vehicle_private', 'odometer_readings', 'vehicle_field_history', 'authorizations', 'documents',
               'oil_changes', 'maintenance', 'maintenance_items', 'maintenance_requests', 'accidents', 'handovers',
               'vehicle_assignments', 'housing_maintenance', 'food_supplies', 'attachments', 'import_batches',
               'renewal_plans', 'renewal_steps', 'cost_lines', 'office_tasks', 'office_reports', 'document_signatures', 'purchase_orders', 'custody_invoice_requests',
               'wh_warehouses', 'wh_locations', 'wh_categories', 'wh_items', 'wh_batches', 'wh_stock', 'wh_movements', 'audit_log']
$$;
revoke execute on function backup_table_list() from public, anon;
alter function public.backup_table_list() set search_path = public;

select 'WAREHOUSE_LEDGER_OK' as result;

-- ===== 0037_warehouse_requests.sql =====
-- 0037: warehouse issue requests (owner request 2026/12/30). Draft -> submitted -> approved/rejected -> issued -> received (or cancelled).
--  * Anyone with 'create' files a request; approval needs approve_maintenance (self approval only by admin).
--  * Issue = posted to the ledger through _wh_post (ref_type 'request'), only from non-excluded locations of the request's warehouse.
--  * Issue needs the keeper signature (wh_issue / wh_issuer) and receipt the receiver signature (wh_receipt / requester),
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

-- ===== 0038_warehouse_counts.sql =====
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

-- ===== 0039_warehouse_assets.sql =====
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

-- ===== 0040_farm_summary.sql =====
-- 0040: one row per farm / site (owner request 2026/12/30: everything of a farm in one place): vehicles, warehouses and stock,
-- assets, open warehouse requests and the farm cost (maintenance, oil, tires, batteries from cost_lines, purchase orders, warehouse issues).
-- Read only view (security_invoker: the caller's own permissions apply). No table changes. ASCII only. Safe to run again.
create or replace view v_farm_summary with (security_invoker = true) as
select s.id as site_id, s.name as site_name, s.company_id, c.name as company_name, s.is_active,
  (select count(*) from vehicles v where v.site_id = s.id and v.deleted_at is null) as vehicles_total,
  (select count(*) from vehicles v where v.site_id = s.id and v.deleted_at is null and v.op_status = 'working') as vehicles_working,
  (select count(*) from wh_warehouses w where w.site_id = s.id and w.is_active) as warehouses,
  (select count(*) from wh_assets a where a.site_id = s.id and a.is_active) as assets_total,
  (select count(*) from wh_assets a where a.site_id = s.id and a.is_active and a.status = 'assigned') as assets_assigned,
  (select count(*) from wh_requests r where r.site_id = s.id and r.status in ('submitted','approved','issued')) as open_requests,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'maintenance'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_maintenance,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'oil'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_oil,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'tires'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_tires,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'batteries'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_batteries,
  (select coalesce(sum(po.total), 0) from purchase_orders po where po.is_active and po.status in ('approved','paid')
      and po.cost_center is not null and btrim(po.cost_center) <> '' and lower(po.cost_center) like '%' || lower(s.name) || '%') as purchase_orders_total,
  (select coalesce(sum(m.qty * coalesce(m.unit_cost, i.last_cost, 0)), 0) from wh_movements m join wh_items i on i.id = m.item_id
      where m.site_id = s.id and m.mv_type = 'issue'
        and not exists (select 1 from wh_movements r where r.reverses_id = m.id)) as warehouse_issues_cost,
  (select coalesce(sum(st.qty * coalesce(i.last_cost, 0)), 0) from wh_stock st join wh_items i on i.id = st.item_id
      join wh_locations l on l.id = st.location_id join wh_warehouses w on w.id = l.warehouse_id where w.site_id = s.id) as stock_value
from sites s left join companies c on c.id = s.company_id;
grant select on v_farm_summary to authenticated;
select 'FARM_SUMMARY_OK' as result;

-- ===== 0041_warehouse_grants.sql =====
-- 0041: tighten grants on the warehouse views and the immutability trigger function (found by security_probe).
-- Views are read-only for the browser roles; the trigger function is not callable by anon. Idempotent, no data change.
revoke all on v_wh_balance from anon;
revoke insert, update, delete, truncate, references, trigger on v_wh_balance from authenticated;
revoke all on v_wh_item_totals from anon;
revoke insert, update, delete, truncate, references, trigger on v_wh_item_totals from authenticated;
revoke all on v_wh_count_due from anon;
revoke insert, update, delete, truncate, references, trigger on v_wh_count_due from authenticated;
revoke all on v_wh_asset_unsigned from anon;
revoke insert, update, delete, truncate, references, trigger on v_wh_asset_unsigned from authenticated;
revoke all on v_farm_summary from anon;
revoke insert, update, delete, truncate, references, trigger on v_farm_summary from authenticated;
revoke execute on function _wh_immutable() from public, anon, authenticated;
select 'WAREHOUSE_GRANTS_OK' as result;

-- ===== 0042_warehouse_po_photo.sql =====
-- 0042: warehouse additions (owner request 2027/01/01, "all five additions").
--  * wh_po_receive(): goods of an approved / paid purchase order enter a section as a normal 'receipt' movement
--    (ref_type purchase_order). Needs admin or edit. The unit cost is required and becomes the item's last cost.
--  * wh_po_unreceive(): undo such a receipt with a reversal movement (admin or approve_maintenance, reason required).
--  * wh_po_list(): what the warehouse keeper needs from a purchase order; the total only with invoices / approve_maintenance.
--  * v_farm_summary: a purchase order received into stock is counted once (when the goods are issued), not twice.
--  * attachments: accepts an item photo (entity_type wh_item, category item_photo).
-- No table or column is added and no row changes. ASCII only. Safe to run more than once.
-- =====================================================================
create or replace function wh_po_receive(p_po uuid, p_item uuid, p_batch uuid, p_to uuid, p_qty numeric, p_cost numeric, p_note text default null, p_key text default null)
returns wh_movements language plpgsql security definer set search_path = public as $$
declare po purchase_orders; m wh_movements; old wh_movements;
begin
  if not _wh_can_write() then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if p_key is not null then
    select * into old from wh_movements where idem_key = p_key;
    if old.id is not null then
      if old.ref_type is distinct from 'purchase_order' or old.ref_id is distinct from p_po then raise exception 'BAD_KEY'; end if;
      return old;
    end if;
  end if;
  select * into po from purchase_orders where id = p_po for share;
  if po.id is null or not po.is_active then raise exception 'PO_NOT_FOUND'; end if;
  if po.status not in ('approved', 'paid') then raise exception 'PO_NOT_APPROVED'; end if;
  if p_to is null then raise exception 'BAD_LOCATION'; end if;
  if p_cost is null or p_cost < 0 then raise exception 'COST_REQUIRED'; end if;
  m := _wh_post('receipt', p_item, p_batch, null, p_to, p_qty, p_cost, coalesce(nullif(trim(p_note), ''), po.po_no), 'purchase_order', po.id, null, null, p_key);
  update wh_items set last_cost = round(p_cost, 2), updated_at = now() where id = p_item and last_cost is distinct from round(p_cost, 2);
  return m;
end $$;

create or replace function wh_po_unreceive(p_id uuid, p_reason text, p_key text default null)
returns wh_movements language plpgsql security definer set search_path = public as $$
declare o wh_movements;
begin
  if not (is_admin() or has_perm_text('approve_maintenance')) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'REASON_REQUIRED'; end if;
  select * into o from wh_movements where id = p_id;
  if o.id is null or o.mv_type <> 'receipt' or o.ref_type is distinct from 'purchase_order' then raise exception 'NOT_FOUND'; end if;
  perform pg_advisory_xact_lock(hashtext('wh_rev:' || o.id::text));
  if exists (select 1 from wh_movements where reverses_id = o.id) then raise exception 'ALREADY_REVERSED'; end if;
  return _wh_post('reversal', o.item_id, o.batch_id, o.to_location_id, null, o.qty, o.unit_cost, p_reason, 'purchase_order', o.ref_id, null, null, p_key, null, o.id);
end $$;

create or replace function wh_po_list(p_id uuid default null)
returns table (id uuid, po_no text, po_date date, company text, supplier_name text, cost_center text, status text, total numeric, received_value numeric, received_lines bigint)
language plpgsql stable security definer set search_path = public as $$
declare money boolean := is_admin() or has_perm('invoices') or has_perm_text('approve_maintenance');
begin
  if not (money or _wh_can_write()) then raise exception 'PERMISSION_DENIED' using errcode = '42501'; end if;
  return query
  select p.id, p.po_no, p.po_date, p.company, p.supplier_name, p.cost_center, p.status, case when money then p.total end,
         case when money then coalesce(r.v, 0) end, coalesce(r.n, 0)
    from purchase_orders p
    left join lateral (select sum(m.qty * coalesce(m.unit_cost, 0)) as v, count(*) as n from wh_movements m
                        where m.ref_type = 'purchase_order' and m.ref_id = p.id and m.mv_type = 'receipt'
                          and not exists (select 1 from wh_movements x where x.reverses_id = m.id)) r on true
   where p.is_active and p.status in ('approved', 'paid') and (p_id is null or p.id = p_id)
   order by p.po_seq desc limit 300;
end $$;

revoke execute on function wh_po_receive(uuid, uuid, uuid, uuid, numeric, numeric, text, text) from public, anon;
revoke execute on function wh_po_unreceive(uuid, text, text) from public, anon;
revoke execute on function wh_po_list(uuid) from public, anon;
grant execute on function wh_po_receive(uuid, uuid, uuid, uuid, numeric, numeric, text, text) to authenticated;
grant execute on function wh_po_unreceive(uuid, text, text) to authenticated;
grant execute on function wh_po_list(uuid) to authenticated;

create or replace view v_farm_summary with (security_invoker = true) as
select s.id as site_id, s.name as site_name, s.company_id, c.name as company_name, s.is_active,
  (select count(*) from vehicles v where v.site_id = s.id and v.deleted_at is null) as vehicles_total,
  (select count(*) from vehicles v where v.site_id = s.id and v.deleted_at is null and v.op_status = 'working') as vehicles_working,
  (select count(*) from wh_warehouses w where w.site_id = s.id and w.is_active) as warehouses,
  (select count(*) from wh_assets a where a.site_id = s.id and a.is_active) as assets_total,
  (select count(*) from wh_assets a where a.site_id = s.id and a.is_active and a.status = 'assigned') as assets_assigned,
  (select count(*) from wh_requests r where r.site_id = s.id and r.status in ('submitted','approved','issued')) as open_requests,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'maintenance'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_maintenance,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'oil'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_oil,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'tires'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_tires,
  (select coalesce(sum(cl.amount), 0) from cost_lines cl where cl.is_active and cl.category = 'batteries'
      and (cl.vehicle_id in (select id from vehicles v where v.site_id = s.id) or (cl.vehicle_id is null and cl.site_name = s.name))) as cost_batteries,
  (select coalesce(sum(greatest(po.total - coalesce((select sum(rm.qty * coalesce(rm.unit_cost, 0)) from wh_movements rm
        where rm.ref_type = 'purchase_order' and rm.ref_id = po.id and rm.mv_type = 'receipt'
          and not exists (select 1 from wh_movements rx where rx.reverses_id = rm.id)), 0), 0)), 0) from purchase_orders po where po.is_active and po.status in ('approved','paid')
      and po.cost_center is not null and btrim(po.cost_center) <> '' and lower(po.cost_center) like '%' || lower(s.name) || '%') as purchase_orders_total,
  (select coalesce(sum(m.qty * coalesce(m.unit_cost, i.last_cost, 0)), 0) from wh_movements m join wh_items i on i.id = m.item_id
      where m.site_id = s.id and m.mv_type = 'issue'
        and not exists (select 1 from wh_movements r where r.reverses_id = m.id)) as warehouse_issues_cost,
  (select coalesce(sum(st.qty * coalesce(i.last_cost, 0)), 0) from wh_stock st join wh_items i on i.id = st.item_id
      join wh_locations l on l.id = st.location_id join wh_warehouses w on w.id = l.warehouse_id where w.site_id = s.id) as stock_value
from sites s left join companies c on c.id = s.company_id;
grant select on v_farm_summary to authenticated;
revoke all on v_farm_summary from anon;
revoke insert, update, delete, truncate, references, trigger on v_farm_summary from authenticated;

alter table attachments drop constraint if exists attachments_entity_type_check;
alter table attachments add constraint attachments_entity_type_check check (entity_type in (
  'vehicle','employee','document','authorization','oil_change','maintenance',
  'accident','handover','housing_maintenance','food_supply','maintenance_request','wh_item'));
alter table attachments drop constraint if exists attachments_category_check;
alter table attachments add constraint attachments_category_check check (category in (
  'oil_invoice','maintenance_invoice','repair_photo','accident_photo','accident_invoice',
  'handover_photo_before','handover_photo_after','handover_signed_form',
  'vehicle_photo','document_image','authorization_image',
  'housing_invoice','food_invoice','other','fault_photo','technical_report','item_photo'));

-- the daily phone alert (edge function "push") reads these with the server role
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant select on v_wh_item_totals, v_wh_balance, wh_items, wh_stock, wh_locations, wh_batches to service_role;
  end if;
end $$;
select 'WAREHOUSE_PO_PHOTO_OK' as result;
