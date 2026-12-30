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
