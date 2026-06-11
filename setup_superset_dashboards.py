#!/usr/bin/env python3
"""
EpiTrack Superset Dashboard Setup
Automatically creates a complete disease surveillance dashboard with 5 pages using the Superset REST API
"""

import requests
import json
import sys
import argparse
from typing import Optional, Dict, Any
import time

# Configuration
SUPERSET_URL = "http://localhost:8088"
API_BASE = f"{SUPERSET_URL}/api/v1"
DB_CONNECTION_NAME = "EpiTrack PostgreSQL"
ADMIN_USER = "admin"
ADMIN_PASS = "admin"


class SupsetDashboardBuilder:
    """Builds EpiTrack dashboard in Superset via REST API"""

    def __init__(self, reset: bool = False):
        self.session = requests.Session()
        self.csrf_token = None
        self.db_id = None
        self.datasets = {}
        self.charts = {}
        self.dashboard_id = None
        self.reset = reset
        self.created_items = {"datasets": [], "charts": [], "dashboard": None}

    def authenticate(self) -> bool:
        """Authenticate with Superset using admin credentials"""
        print("[*] Authenticating with Superset...")
        try:
            login_data = {"username": ADMIN_USER, "password": ADMIN_PASS, "refresh": True}
            response = self.session.post(f"{API_BASE}/security/login", json=login_data)
            if response.status_code == 200:
                csrf_response = self.session.get(f"{API_BASE}/security/csrf_token/")
                if csrf_response.status_code == 200:
                    self.csrf_token = csrf_response.json()["result"]
                    print("[✓] Authentication successful")
                    return True
                else:
                    self.csrf_token = ""
                    return True
            else:
                print(f"[!] Authentication failed: {response.status_code}")
                return False
        except Exception as e:
            print(f"[!] Authentication error: {e}")
            return False

    def get_database_id(self) -> bool:
        """Get or create database connection"""
        print(f"[*] Fetching database: {DB_CONNECTION_NAME}...")
        try:
            response = self.session.get(f"{API_BASE}/databases/")
            if response.status_code == 200:
                for db in response.json().get("result", []):
                    if db["database_name"] == DB_CONNECTION_NAME:
                        self.db_id = db["id"]
                        print(f"[✓] Found: {DB_CONNECTION_NAME} (ID: {self.db_id})")
                        return True
            print(f"[*] Creating new database connection...")
            return self.create_database_connection()
        except Exception as e:
            print(f"[!] Error: {e}")
            return False

    def create_database_connection(self) -> bool:
        """Create PostgreSQL database connection"""
        try:
            db_uri = "postgresql://epitrack_user:epitrack_pass@localhost:5432/epitrack"
            db_data = {
                "database_name": DB_CONNECTION_NAME,
                "sqlalchemy_uri": db_uri,
                "engine": "postgresql",
            }
            headers = {"X-CSRFToken": self.csrf_token} if self.csrf_token else {}
            response = self.session.post(f"{API_BASE}/databases/", json=db_data, headers=headers)
            if response.status_code == 201:
                self.db_id = response.json()["id"]
                print(f"[✓] Created: {DB_CONNECTION_NAME} (ID: {self.db_id})")
                return True
            else:
                print(f"[!] Failed: {response.status_code}")
                return False
        except Exception as e:
            print(f"[!] Error: {e}")
            return False

    def create_or_update_dataset(self, table_name: str) -> Optional[int]:
        """Create a dataset from a table/view"""
        print(f"[*] Dataset '{table_name}'...", end=" ")
        try:
            response = self.session.get(f"{API_BASE}/datasets/")
            if response.status_code == 200:
                for ds in response.json().get("result", []):
                    if ds.get("table_name") == table_name:
                        print(f"exists (ID: {ds['id']})")
                        self.datasets[table_name] = ds["id"]
                        return ds["id"]

            dataset_data = {"database": self.db_id, "table_name": table_name, "schema": "public"}
            headers = {"X-CSRFToken": self.csrf_token} if self.csrf_token else {}
            response = self.session.post(f"{API_BASE}/datasets/", json=dataset_data, headers=headers)
            if response.status_code == 201:
                dataset_id = response.json()["id"]
                self.datasets[table_name] = dataset_id
                self.created_items["datasets"].append({"name": table_name, "id": dataset_id})
                print(f"created (ID: {dataset_id})")
                return dataset_id
            else:
                print(f"failed")
                return None
        except Exception as e:
            print(f"error: {e}")
            return None

    def create_chart(self, chart_name: str, dataset_id: int, viz_type: str, query_context: Dict) -> Optional[int]:
        """Create a chart"""
        try:
            chart_data = {
                "slice_name": chart_name,
                "description": f"EpiTrack Dashboard - {chart_name}",
                "viz_type": viz_type,
                "datasource_id": dataset_id,
                "datasource_type": "table",
                "params": json.dumps(query_context),
            }
            headers = {"X-CSRFToken": self.csrf_token} if self.csrf_token else {}
            response = self.session.post(f"{API_BASE}/chart/", json=chart_data, headers=headers)
            if response.status_code == 201:
                chart_id = response.json()["id"]
                self.charts[chart_name] = chart_id
                self.created_items["charts"].append({"name": chart_name, "id": chart_id})
                print(f"[✓] {chart_name} (ID: {chart_id})")
                return chart_id
            else:
                print(f"[!] Failed: {response.status_code}")
                return None
        except Exception as e:
            print(f"[!] Error: {e}")
            return None

    def build_page_1_global_disease_map(self):
        """Page 1: Global Disease Map"""
        print("\n[*] Page 1: Global Disease Map")
        dataset_id = self.create_or_update_dataset("mv_global_burden_summary")
        if not dataset_id:
            return
        self.create_chart("World Map - Incidence", dataset_id, "world_map", {"datasource": f"table__{dataset_id}", "viz_type": "world_map", "columns": ["country_name"], "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "incidence_per_100k"}, "aggregate": "AVG"}]})
        self.create_chart("Total Cases", dataset_id, "big_number", {"datasource": f"table__{dataset_id}", "viz_type": "big_number", "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "cases"}, "aggregate": "SUM"}]})
        self.create_chart("Total Deaths", dataset_id, "big_number", {"datasource": f"table__{dataset_id}", "viz_type": "big_number", "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "deaths"}, "aggregate": "SUM"}]})
        self.create_chart("Incidence Trend", dataset_id, "line", {"datasource": f"table__{dataset_id}", "viz_type": "line", "columns": ["year"], "groupby": ["disease_name"], "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "incidence_per_100k"}, "aggregate": "AVG"}]})

    def build_page_2_us_outbreak_tracker(self):
        """Page 2: US Outbreak Tracker"""
        print("\n[*] Page 2: US Outbreak Tracker")
        dataset_id = self.create_or_update_dataset("mv_us_weekly_trends")
        if not dataset_id:
            return
        self.create_chart("Top States", dataset_id, "bar", {"datasource": f"table__{dataset_id}", "viz_type": "bar", "columns": ["state_name"], "groupby": ["state_name"], "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "current_week_cases"}, "aggregate": "SUM"}], "limit": 10})
        self.create_chart("Weekly Trend", dataset_id, "line", {"datasource": f"table__{dataset_id}", "viz_type": "line", "columns": ["mmwr_week"], "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "current_week_cases"}, "aggregate": "SUM"}]})

    def build_page_3_epidemic_curve(self):
        """Page 3: Epidemic Curve"""
        print("\n[*] Page 3: Epidemic Curve")
        dataset_id = self.create_or_update_dataset("mv_us_weekly_trends")
        if not dataset_id:
            return
        self.create_chart("Cases Timeline", dataset_id, "area", {"datasource": f"table__{dataset_id}", "viz_type": "area", "columns": ["report_date"], "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "current_week_cases"}, "aggregate": "SUM"}]})
        self.create_chart("YTD Cumulative", dataset_id, "bar", {"datasource": f"table__{dataset_id}", "viz_type": "bar", "columns": ["state_name"], "groupby": ["state_name"], "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "cumulative_ytd"}, "aggregate": "MAX"}]})

    def build_page_4_who_outbreak_alerts(self):
        """Page 4: WHO Outbreak Alerts"""
        print("\n[*] Page 4: WHO Outbreak Alerts")
        dataset_id = self.create_or_update_dataset("outbreak_alerts")
        if not dataset_id:
            return
        self.create_chart("Alerts Table", dataset_id, "table", {"datasource": f"table__{dataset_id}", "viz_type": "table", "columns": ["alert_date", "disease_name_raw", "country_name_raw", "severity", "title"]})
        self.create_chart("Severity Distribution", dataset_id, "pie", {"datasource": f"table__{dataset_id}", "viz_type": "pie", "columns": ["severity"], "groupby": ["severity"], "metrics": [{"expressionType": "COUNT"}]})
        self.create_chart("Countries", dataset_id, "bar", {"datasource": f"table__{dataset_id}", "viz_type": "bar", "columns": ["country_name_raw"], "groupby": ["country_name_raw"], "metrics": [{"expressionType": "COUNT"}], "limit": 10})
        self.create_chart("Alert Count", dataset_id, "big_number", {"datasource": f"table__{dataset_id}", "viz_type": "big_number", "metrics": [{"expressionType": "COUNT"}]})

    def build_page_5_disease_reference(self):
        """Page 5: Disease Reference"""
        print("\n[*] Page 5: Disease Reference")
        dataset_id = self.create_or_update_dataset("diseases")
        if not dataset_id:
            return
        self.create_chart("Disease Reference", dataset_id, "table", {"datasource": f"table__{dataset_id}", "viz_type": "table", "columns": ["disease_name", "icd10_code", "r0_low", "r0_high", "case_fatality_rate", "transmission_route"]})
        self.create_chart("CFR by Disease", dataset_id, "bar", {"datasource": f"table__{dataset_id}", "viz_type": "bar", "columns": ["disease_name"], "groupby": ["disease_name"], "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "case_fatality_rate"}, "aggregate": "MAX"}]})

    def create_dashboard(self) -> Optional[int]:
        """Create dashboard"""
        print("\n[*] Creating dashboard...")
        try:
            dashboard_data = {
                "dashboard_title": "EpiTrack: Global Disease Surveillance",
                "description": "Comprehensive disease surveillance dashboard with WHO and CDC data",
            }
            headers = {"X-CSRFToken": self.csrf_token} if self.csrf_token else {}
            response = self.session.post(f"{API_BASE}/dashboard/", json=dashboard_data, headers=headers)
            if response.status_code == 201:
                self.dashboard_id = response.json()["id"]
                self.created_items["dashboard"] = {"name": "EpiTrack Dashboard", "id": self.dashboard_id}
                print(f"[✓] Dashboard created (ID: {self.dashboard_id})")
                return self.dashboard_id
            else:
                print(f"[!] Failed: {response.status_code}")
                return None
        except Exception as e:
            print(f"[!] Error: {e}")
            return None

    def add_charts_to_dashboard(self):
        """Add charts to dashboard"""
        print("\n[*] Adding charts to dashboard...")
        if not self.dashboard_id or not self.charts:
            return False
        try:
            response = self.session.get(f"{API_BASE}/dashboard/{self.dashboard_id}")
            if response.status_code != 200:
                return False
            dashboard_data = response.json()
            positions = {}
            for idx, (chart_name, chart_id) in enumerate(self.charts.items()):
                row, col = idx // 2, (idx % 2) * 6
                positions[str(chart_id)] = {
                    "type": "CHART",
                    "id": str(chart_id),
                    "meta": {"width": 6, "height": 8, "chartId": chart_id},
                    "x": col,
                    "y": row * 8,
                }
            dashboard_data["dashboard_layout"] = {"type": "DASHBOARD_GRID_L", "components": positions}
            headers = {"X-CSRFToken": self.csrf_token} if self.csrf_token else {}
            response = self.session.put(f"{API_BASE}/dashboard/{self.dashboard_id}", json=dashboard_data, headers=headers)
            if response.status_code == 200:
                print(f"[✓] {len(self.charts)} charts added")
                return True
            else:
                print(f"[!] Failed: {response.status_code}")
                return False
        except Exception as e:
            print(f"[!] Error: {e}")
            return False

    def run(self) -> bool:
        """Execute setup"""
        print("=" * 60)
        print("EpiTrack Superset Dashboard Setup")
        print("=" * 60)

        if not self.authenticate():
            return False
        if not self.get_database_id():
            return False

        print("\n[*] Building dashboard pages...")
        self.build_page_1_global_disease_map()
        time.sleep(0.5)
        self.build_page_2_us_outbreak_tracker()
        time.sleep(0.5)
        self.build_page_3_epidemic_curve()
        time.sleep(0.5)
        self.build_page_4_who_outbreak_alerts()
        time.sleep(0.5)
        self.build_page_5_disease_reference()

        if not self.create_dashboard():
            return False
        if not self.add_charts_to_dashboard():
            return False

        self.print_summary()
        return True

    def print_summary(self):
        """Print summary"""
        print("\n" + "=" * 60)
        print("✓ DASHBOARD SETUP COMPLETE")
        print("=" * 60)
        print(f"\nDatasets: {len(self.created_items['datasets'])}")
        for ds in self.created_items["datasets"]:
            print(f"  • {ds['name']}")
        print(f"\nCharts: {len(self.created_items['charts'])}")
        for chart in self.created_items["charts"]:
            print(f"  • {chart['name']}")
        print(f"\n🎯 DASHBOARD URL:")
        print(f"   {SUPERSET_URL}/superset/dashboard/{self.dashboard_id}/")
        print("=" * 60 + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Setup EpiTrack Superset Dashboard")
    parser.add_argument("--reset", action="store_true", help="Reset existing dashboard")
    args = parser.parse_args()
    builder = SupsetDashboardBuilder(reset=args.reset)
    success = builder.run()
    sys.exit(0 if success else 1)
