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
