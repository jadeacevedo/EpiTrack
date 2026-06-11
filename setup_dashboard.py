#!/usr/bin/env python3
"""
EpiTrack Superset Dashboard Setup using JWT authentication
"""
import requests
import json
import sys
import argparse
import time
from typing import Optional, Dict, Any

SUPERSET_URL = "http://localhost:8088"
API_BASE = f"{SUPERSET_URL}/api/v1"
DB_CONNECTION_NAME = "EpiTrack PostgreSQL"
ADMIN_USER = "admin"
ADMIN_PASS = "admin"


class EpiTrackDashboardBuilder:
    """Builds EpiTrack dashboard in Superset via REST API"""

    def __init__(self):
        self.session = requests.Session()
        self.jwt_token = None
        self.db_id = None
        self.datasets = {}
        self.charts = {}
        self.dashboard_id = None
        self.created_items = {"datasets": [], "charts": [], "dashboard": None}

    def auth_headers(self):
        """Return headers with JWT token"""
        if self.jwt_token:
            return {"Authorization": f"Bearer {self.jwt_token}"}
        return {}

    def login(self) -> bool:
        """Authenticate and get JWT token"""
        print("[*] Logging in...")
        try:
            login_data = {
                "username": ADMIN_USER,
                "password": ADMIN_PASS,
                "provider": "db",
                "refresh": True
            }
            response = self.session.post(f"{API_BASE}/security/login", json=login_data)
            if response.status_code == 200:
                self.jwt_token = response.json()["access_token"]
                print("[✓] Login successful")
                return True
            else:
                print(f"[!] Login failed: {response.status_code}")
                return False
        except Exception as e:
            print(f"[!] Login error: {e}")
            return False

    def get_or_create_database(self) -> bool:
        """Get or create database connection"""
        print(f"[*] Setting up database: {DB_CONNECTION_NAME}...")
        try:
            response = self.session.get(f"{API_BASE}/databases/", headers=self.auth_headers())
            if response.status_code == 200:
                for db in response.json().get("result", []):
                    if db["database_name"] == DB_CONNECTION_NAME:
                        self.db_id = db["id"]
                        print(f"[✓] Database found (ID: {self.db_id})")
                        return True

            # Create new database
            print(f"[*] Creating database...")
            db_data = {
                "database_name": DB_CONNECTION_NAME,
                "sqlalchemy_uri": "postgresql://epitrack_user:epitrack_pass@localhost:5432/epitrack",
                "engine": "postgresql",
            }
            response = self.session.post(
                f"{API_BASE}/databases/",
                json=db_data,
                headers=self.auth_headers()
            )
            if response.status_code == 201:
                self.db_id = response.json()["id"]
                print(f"[✓] Database created (ID: {self.db_id})")
                return True
            else:
                print(f"[!] Failed to create database: {response.status_code}")
                return False
        except Exception as e:
            print(f"[!] Error: {e}")
            return False

    def create_dataset(self, table_name: str) -> Optional[int]:
        """Create a dataset"""
        print(f"[*] Dataset '{table_name}'...", end=" ")
        try:
            # Check if exists
            response = self.session.get(f"{API_BASE}/datasets/", headers=self.auth_headers())
            if response.status_code == 200:
                for ds in response.json().get("result", []):
                    if ds.get("table_name") == table_name:
                        print(f"exists (ID: {ds['id']})")
                        self.datasets[table_name] = ds["id"]
                        return ds["id"]

            # Create new
            dataset_data = {
                "database": self.db_id,
                "table_name": table_name,
                "schema": "public",
            }
            response = self.session.post(
                f"{API_BASE}/datasets/",
                json=dataset_data,
                headers=self.auth_headers()
            )
            if response.status_code == 201:
                dataset_id = response.json()["id"]
                self.datasets[table_name] = dataset_id
                self.created_items["datasets"].append({"name": table_name, "id": dataset_id})
                print(f"created (ID: {dataset_id})")
                return dataset_id
            else:
                print(f"failed ({response.status_code})")
                return None
        except Exception as e:
            print(f"error: {e}")
            return None

    def create_chart(self, name: str, dataset_id: int, viz_type: str, context: Dict[str, Any]) -> Optional[int]:
        """Create a chart"""
        try:
            chart_data = {
                "slice_name": name,
                "description": f"EpiTrack: {name}",
                "viz_type": viz_type,
                "datasource_id": dataset_id,
                "datasource_type": "table",
                "params": json.dumps(context),
            }
            response = self.session.post(
                f"{API_BASE}/chart/",
                json=chart_data,
                headers=self.auth_headers()
            )
            if response.status_code == 201:
                chart_id = response.json()["id"]
                self.charts[name] = chart_id
                self.created_items["charts"].append({"name": name, "id": chart_id})
                print(f"[✓] {name} (ID: {chart_id})")
                return chart_id
            return None
        except Exception as e:
            print(f"[!] {e}")
            return None

    def build_dashboard(self):
        """Build all dashboard pages"""
        print("\n=== Building Dashboard Pages ===\n")

        # Page 1: Global Disease Map
        print("[PAGE 1] Global Disease Map")
        ds_id = self.create_dataset("mv_global_burden_summary")
        if ds_id:
            self.create_chart("World Map", ds_id, "world_map", {
                "datasource": f"table__{ds_id}", "columns": ["country_name"],
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "incidence_per_100k"}, "aggregate": "AVG"}]
            })
            self.create_chart("Total Cases", ds_id, "big_number", {
                "datasource": f"table__{ds_id}",
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "cases"}, "aggregate": "SUM"}]
            })
            self.create_chart("Total Deaths", ds_id, "big_number", {
                "datasource": f"table__{ds_id}",
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "deaths"}, "aggregate": "SUM"}]
            })
            self.create_chart("Incidence by Year", ds_id, "line", {
                "datasource": f"table__{ds_id}", "columns": ["year"],
                "groupby": ["disease_name"],
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "incidence_per_100k"}, "aggregate": "AVG"}]
            })

        # Page 2: US Outbreak Tracker
        print("\n[PAGE 2] US Outbreak Tracker")
        ds_id = self.create_dataset("mv_us_weekly_trends")
        if ds_id:
            self.create_chart("Top States by Cases", ds_id, "bar", {
                "datasource": f"table__{ds_id}", "columns": ["state_name"],
                "groupby": ["state_name"],
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "current_week_cases"}, "aggregate": "SUM"}],
                "limit": 10
            })
            self.create_chart("Weekly Trend", ds_id, "line", {
                "datasource": f"table__{ds_id}", "columns": ["mmwr_week"],
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "current_week_cases"}, "aggregate": "SUM"}]
            })

        # Page 3: Epidemic Curve
        print("\n[PAGE 3] Epidemic Curve")
        ds_id = self.create_dataset("mv_us_weekly_trends")
        if ds_id:
            self.create_chart("Cases Timeline", ds_id, "area", {
                "datasource": f"table__{ds_id}", "columns": ["report_date"],
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "current_week_cases"}, "aggregate": "SUM"}]
            })
            self.create_chart("YTD Cumulative", ds_id, "bar", {
                "datasource": f"table__{ds_id}", "columns": ["state_name"],
                "groupby": ["state_name"],
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "cumulative_ytd"}, "aggregate": "MAX"}]
            })

        # Page 4: WHO Alerts
        print("\n[PAGE 4] WHO Outbreak Alerts")
        ds_id = self.create_dataset("outbreak_alerts")
        if ds_id:
            self.create_chart("Alert Table", ds_id, "table", {
                "datasource": f"table__{ds_id}",
                "columns": ["alert_date", "disease_name_raw", "country_name_raw", "severity", "title"]
            })
            self.create_chart("Alerts by Severity", ds_id, "pie", {
                "datasource": f"table__{ds_id}", "columns": ["severity"],
                "groupby": ["severity"],
                "metrics": [{"expressionType": "COUNT"}]
            })
            self.create_chart("Top Countries", ds_id, "bar", {
                "datasource": f"table__{ds_id}", "columns": ["country_name_raw"],
                "groupby": ["country_name_raw"],
                "metrics": [{"expressionType": "COUNT"}],
                "limit": 10
            })
            self.create_chart("Total Alerts", ds_id, "big_number", {
                "datasource": f"table__{ds_id}",
                "metrics": [{"expressionType": "COUNT"}]
            })

        # Page 5: Disease Reference
        print("\n[PAGE 5] Disease Reference & R0 Explorer")
        ds_id = self.create_dataset("diseases")
        if ds_id:
            self.create_chart("Disease Reference Table", ds_id, "table", {
                "datasource": f"table__{ds_id}",
                "columns": ["disease_name", "icd10_code", "r0_low", "r0_high", "case_fatality_rate", "transmission_route"]
            })
            self.create_chart("Case Fatality Rate", ds_id, "bar", {
                "datasource": f"table__{ds_id}", "columns": ["disease_name"],
                "groupby": ["disease_name"],
                "metrics": [{"expressionType": "SIMPLE", "column": {"column_name": "case_fatality_rate"}, "aggregate": "MAX"}]
            })

    def create_dashboard(self) -> bool:
        """Create main dashboard and add charts"""
        print("\n[*] Creating dashboard...")
        try:
            dashboard_data = {
                "dashboard_title": "EpiTrack: Global Disease Surveillance",
                "description": "Comprehensive disease surveillance dashboard",
            }
            response = self.session.post(
                f"{API_BASE}/dashboard/",
                json=dashboard_data,
                headers=self.auth_headers()
            )
            if response.status_code == 201:
                self.dashboard_id = response.json()["id"]
                self.created_items["dashboard"] = {
                    "name": "EpiTrack Dashboard",
                    "id": self.dashboard_id
                }
                print(f"[✓] Dashboard created (ID: {self.dashboard_id})")

                # Add charts to dashboard
                print(f"[*] Adding {len(self.charts)} charts...")
                response = self.session.get(
                    f"{API_BASE}/dashboard/{self.dashboard_id}",
                    headers=self.auth_headers()
                )
                if response.status_code == 200:
                    dashboard = response.json()
                    positions = {}
                    for idx, (name, chart_id) in enumerate(self.charts.items()):
                        row = idx // 2
                        col = (idx % 2) * 6
                        positions[str(chart_id)] = {
                            "type": "CHART",
                            "id": str(chart_id),
                            "meta": {"width": 6, "height": 8, "chartId": chart_id},
                            "x": col,
                            "y": row * 8,
                        }
                    dashboard["dashboard_layout"] = {
                        "type": "DASHBOARD_GRID_L",
                        "components": positions,
                    }
                    response = self.session.put(
                        f"{API_BASE}/dashboard/{self.dashboard_id}",
                        json=dashboard,
                        headers=self.auth_headers()
                    )
                    if response.status_code == 200:
                        print(f"[✓] Charts added to dashboard")
                        return True
            else:
                print(f"[!] Failed: {response.status_code}")
                return False
        except Exception as e:
            print(f"[!] Error: {e}")
            return False

    def print_summary(self):
        """Print summary"""
        print("\n" + "=" * 60)
        print("✓ DASHBOARD SETUP COMPLETE")
        print("=" * 60)
        print(f"\n📊 Datasets: {len(self.created_items['datasets'])}")
        for ds in self.created_items["datasets"]:
            print(f"  • {ds['name']}")
        print(f"\n📈 Charts: {len(self.created_items['charts'])}")
        for chart in self.created_items["charts"]:
            print(f"  • {chart['name']}")
        if self.created_items["dashboard"]:
            print(f"\n🎯 Dashboard:")
            print(f"  • {self.created_items['dashboard']['name']}")
        print(f"\n{'='*60}")
        print(f"🔗 OPEN DASHBOARD:")
        print(f"   {SUPERSET_URL}/superset/dashboard/{self.dashboard_id}/")
        print(f"{'='*60}\n")

    def run(self) -> bool:
        """Run setup"""
        print("=" * 60)
        print("EpiTrack Superset Dashboard Setup")
        print("=" * 60)

        if not self.login():
            return False
        if not self.get_or_create_database():
            return False

        self.build_dashboard()
        if not self.create_dashboard():
            return False

        self.print_summary()
        return True


if __name__ == "__main__":
    builder = EpiTrackDashboardBuilder()
    success = builder.run()
    sys.exit(0 if success else 1)
