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
