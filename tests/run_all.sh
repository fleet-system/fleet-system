#!/usr/bin/env bash
# Runs every automated check in order and prints one summary line per suite.
# Usage: bash tests/run_all.sh [OUTDIR]
set -u
cd "$(dirname "$0")"
OUT=${1:-/tmp/fleet-test-out}; mkdir -p "$OUT"
export PGHOST=/tmp PGPORT=5433 PGUSER=postgres
LOGDIR="$OUT" bash start_local.sh >/dev/null
summary=()
note() { summary+=("$1"); echo "$1"; }

n=$(bash run_tests.sh 2>&1 | tee "$OUT/db.log" | grep -c '^PASS'); err=$(grep -c 'ERROR' "$OUT/db.log")
note "database rules (schema_tests.sql): PASS $n, FAIL $err"
bash reset_ui_db.sh >/dev/null
n=$(psql -d fleet_ui -X -f renewal_db_tests.sql 2>&1 | tee "$OUT/renewal_db.log" | grep -c 'PASS:'); err=$(grep -c 'ERROR' "$OUT/renewal_db.log")
note "renewal plan rules (renewal_db_tests.sql): PASS $n, FAIL $err"
bash reset_ui_db.sh >/dev/null
n=$(psql -d fleet_ui -X -f warehouse_db_tests.sql 2>&1 | tee "$OUT/warehouse_db.log" | grep -c 'PASS:'); err=$(grep -c 'ERROR' "$OUT/warehouse_db.log")
note "warehouse rules (warehouse_db_tests.sql): PASS $n, FAIL $err"
bash reset_ui_db.sh >/dev/null
n=$(psql -d fleet_ui -X -f warehouse_ledger_tests.sql 2>&1 | tee "$OUT/warehouse_ledger.log" | grep -c 'PASS:'); err=$(grep -c 'ERROR' "$OUT/warehouse_ledger.log")
note "warehouse ledger (warehouse_ledger_tests.sql): PASS $n, FAIL $err"
bash reset_ui_db.sh >/dev/null
n=$(psql -d fleet_ui -X -f warehouse_requests_tests.sql 2>&1 | tee "$OUT/warehouse_requests_tests.log" | grep -c 'PASS:'); err=$(grep -c 'ERROR' "$OUT/warehouse_requests_tests.log")
note "warehouse requests (warehouse_requests_tests.sql): PASS $n, FAIL $err"
bash reset_ui_db.sh >/dev/null
n=$(psql -d fleet_ui -X -f warehouse_counts_assets_tests.sql 2>&1 | tee "$OUT/warehouse_counts_assets_tests.log" | grep -c 'PASS:'); err=$(grep -c 'ERROR' "$OUT/warehouse_counts_assets_tests.log")
note "warehouse counts and assets (warehouse_counts_assets_tests.sql): PASS $n, FAIL $err"
bash reset_ui_db.sh >/dev/null
n=$(psql -d fleet_ui -X -f warehouse_po_tests.sql 2>&1 | tee "$OUT/warehouse_po_tests.log" | grep -c 'PASS:'); err=$(grep -c 'ERROR' "$OUT/warehouse_po_tests.log")
note "warehouse purchase receiving (warehouse_po_tests.sql): PASS $n, FAIL $err"
for tz in UTC America/New_York Asia/Riyadh Pacific/Kiritimati; do note "$(TZ=$tz node unit_js.mjs | head -1)"; done

for t in ui_check ui_phase3 ui_phase4 ui_phase5 ui_phase6 ui_phase7 ui_requests ui_freetext ui_nav ui_mobile_field ui_persistence ui_vehicle_card ui_backup ui_insurance_owner ui_vehicle_admin ui_logo ui_request_archive ui_vehicle_auth ui_excel_link ui_vehicle_owners ui_dashboard_status ui_dashboard_docs ui_renewal_pdf ui_renewal_plan ui_excel_renewal ui_push ui_command ui_costs ui_custody ui_custody_add ui_predict ui_office ui_lazy ui_request_costs ui_signatures ui_purchase ui_qr ui_cost_merge custody_sync_test ui_a11y ui_csv ui_kpi ui_vehicle_cats ui_fleetms ui_board robust_ui ui_warehouse ui_warehouse_ops ui_warehouse_scan ui_warehouse_po ui_quick; do
  bash reset_ui_db.sh >/dev/null
  python3 -I $t.py "$OUT/$t" > "$OUT/$t.log" 2>&1
  s=$(grep -E '^PASS [0-9]+ FAIL [0-9]+' "$OUT/$t.log" | tail -1); [ -z "$s" ] && s=$(grep -E '^(PASS|PASSED|ALL UI CHECKS PASSED)' "$OUT/$t.log" | head -1)
  note "$t: $s $(grep -E '^FAIL' "$OUT/$t.log" | head -1) $(grep -c Traceback "$OUT/$t.log") crash"
done
bash reset_ui_db.sh >/dev/null
node excel_feed_test.mjs "$OUT/excel_feed" > "$OUT/excel_feed.log" 2>&1
note "excel_feed (linked Excel file): $(grep -E '^PASS [0-9]+ FAIL' "$OUT/excel_feed.log") $(grep -E '^FAIL' "$OUT/excel_feed.log" | head -1)"
node push_logic_test.mjs > "$OUT/push_logic.log" 2>&1
note "push_logic (phone notification messages): $(grep -E '^PASS [0-9]+ FAIL' "$OUT/push_logic.log") $(grep -E '^FAIL' "$OUT/push_logic.log" | head -1)"
node push_daily_test.mjs > "$OUT/push_daily.log" 2>&1
note "push_daily (daily phone alerts): $(grep -E '^PASS [0-9]+ FAIL' "$OUT/push_daily.log") $(grep -E '^FAIL' "$OUT/push_daily.log" | head -1)"
python3 -I backup_restore_tests.py > "$OUT/backup_db.log" 2>&1
note "backup_restore_tests (scratch DB): $(grep -E '^PASS' "$OUT/backup_db.log") $(grep -E '^FAIL' "$OUT/backup_db.log")"
bash reset_ui_db.sh >/dev/null
python3 -I security_probe.py > "$OUT/security.log" 2>&1
note "security_probe: $(grep -E '^PASS' "$OUT/security.log") $(grep -E '^FAIL' "$OUT/security.log")"
bash reset_ui_db.sh >/dev/null
psql -d fleet_ui -q -v ON_ERROR_STOP=1 -f bulk_seed.sql >/dev/null 2>&1
python3 -I calc_audit.py > "$OUT/calc.log" 2>&1
note "calc_audit (large data): $(grep -E '^PASS' "$OUT/calc.log") $(grep -E '^FAIL' "$OUT/calc.log")"
python3 -I bulk_ui.py "$OUT/bulk" > "$OUT/bulk.log" 2>&1
note "bulk_ui (large data, 1000-row cap): $(grep -E '^PASS' "$OUT/bulk.log") $(grep -E '^FAIL' "$OUT/bulk.log")"
bash reset_ui_db.sh >/dev/null
echo; echo "===== SUMMARY ====="; printf '%s\n' "${summary[@]}"
