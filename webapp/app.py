from __future__ import annotations

import json
import os
import shlex
import sqlite3
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from flask import Flask, flash, redirect, render_template, request, url_for

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT / "data"
DB_PATH = DATA_DIR / "wuo-web.sqlite3"
MODULE_PATH = ROOT / "src" / "WUpdateOffline.psm1"
BUNDLE_SCRIPT = ROOT / "scripts" / "New-OfflineBundle.ps1"
WSUS_CAB_SCRIPT = ROOT / "scripts" / "Update-WsusScanCab.ps1"
WSUS_CAB_PATH = DATA_DIR / "wsusscn2.cab"


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def get_powershell() -> str:
    configured = os.environ.get("WUO_POWERSHELL")
    if configured:
        return configured
    return "pwsh" if os.name != "nt" else "powershell.exe"


def create_app(test_config: dict[str, Any] | None = None) -> Flask:
    app = Flask(__name__)
    app.config.from_mapping(SECRET_KEY=os.environ.get("WUO_SECRET_KEY", "dev-only-change-me"))
    if test_config:
        app.config.update(test_config)

    DATA_DIR.mkdir(parents=True, exist_ok=True)
    init_db()

    @app.get("/")
    def dashboard():
        summary = load_summary()
        jobs = query_db("SELECT * FROM jobs ORDER BY id DESC LIMIT 8")
        computers = query_db("SELECT * FROM computers ORDER BY missing_count DESC, computer_name LIMIT 20")
        return render_template("dashboard.html", summary=summary, jobs=jobs, computers=computers)

    @app.get("/inventory")
    def inventory():
        computers = query_db("SELECT * FROM computers ORDER BY computer_name")
        return render_template("inventory.html", computers=computers)

    @app.get("/reports")
    def reports():
        missing = query_db(
            """
            SELECT kb, title, COUNT(*) AS affected
            FROM missing_updates
            GROUP BY kb, title
            ORDER BY affected DESC, kb
            """
        )
        by_product = query_db(
            """
            SELECT product, COUNT(*) AS total, SUM(missing_count) AS missing_total
            FROM computers
            GROUP BY product
            ORDER BY product
            """
        )
        return render_template("reports.html", missing=missing, by_product=by_product)

    @app.get("/actions")
    def actions():
        wsus_cab = {"path": str(WSUS_CAB_PATH), "exists": WSUS_CAB_PATH.exists(), "updated_at": datetime.fromtimestamp(WSUS_CAB_PATH.stat().st_mtime, timezone.utc).isoformat() if WSUS_CAB_PATH.exists() else None}
        return render_template("actions.html", wsus_cab=wsus_cab)

    @app.post("/actions/wsusscn2")
    def download_wsusscn2():
        output_path = resolve_repo_path(request.form.get("output_path"), WSUS_CAB_PATH)
        command = [get_powershell(), "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(WSUS_CAB_SCRIPT), "-OutputPath", str(output_path)]
        job_id = run_process_job("download-wsusscn2", command)
        flash(f"wsusscn2.cab indirme/güncelleme işi tamamlandı: #{job_id}. Sonuç ve doğrulama bilgileri iş detayında görünebilir.", "success")
        return redirect(url_for("actions"))

    @app.post("/actions/scan")
    def scan():
        computers = parse_lines(request.form.get("computers", ""))
        if not computers:
            flash("En az bir bilgisayar adı girin.", "error")
            return redirect(url_for("actions"))
        output = DATA_DIR / "outgoing" / "scan-results.json"
        cab_path = resolve_repo_path(request.form.get("wsus_cab_path"), WSUS_CAB_PATH)
        cab_arg = f" -WsusScanCabPath {quote_ps(str(cab_path))}" if cab_path.exists() else ""
        ps = (
            f"Import-Module {quote_ps(str(MODULE_PATH))}; "
            f"Invoke-WuoOfflineScan -ComputerName @({','.join(quote_ps(c) for c in computers)}) "
            f"-OutputPath {quote_ps(str(output))}{cab_arg}"
        )
        job_id = run_job("offline-scan", ps)
        refresh_scan_results(output)
        flash(f"Tarama işi çalıştırıldı: #{job_id}", "success")
        return redirect(url_for("dashboard"))

    @app.post("/actions/manifest")
    def manifest():
        scan_path = resolve_repo_path(request.form.get("scan_path"), DATA_DIR / "incoming" / "scan-results.json")
        db_path_raw = (request.form.get("update_db_path") or "").strip()
        db_path = resolve_repo_path(db_path_raw, None) if db_path_raw else None
        output = DATA_DIR / "outgoing" / "download-manifest.json"
        db_arg = f" -UpdateDatabasePath {quote_ps(str(db_path))}" if db_path and db_path.exists() else ""
        ps = (
            f"Import-Module {quote_ps(str(MODULE_PATH))}; "
            f"New-WuoDownloadManifest -ScanResultPath {quote_ps(str(scan_path))}{db_arg} "
            f"-OutputPath {quote_ps(str(output))}"
        )
        job_id = run_job("manifest", ps)
        refresh_manifest(output)
        flash(f"Manifest işi çalıştırıldı: #{job_id}", "success")
        return redirect(url_for("dashboard"))

    @app.post("/actions/bundle")
    def bundle():
        manifest_path = resolve_repo_path(request.form.get("manifest_path"), DATA_DIR / "outgoing" / "download-manifest.json")
        bundle_path = resolve_repo_path(request.form.get("bundle_path"), DATA_DIR / "outgoing" / "offline-bundle")
        command = [get_powershell(), "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(BUNDLE_SCRIPT), "-ManifestPath", str(manifest_path), "-BundlePath", str(bundle_path)]
        job_id = run_process_job("bundle", command)
        flash(f"Bundle indirme işi çalıştırıldı: #{job_id}", "success")
        return redirect(url_for("dashboard"))

    @app.post("/actions/deploy")
    def deploy():
        computers = parse_lines(request.form.get("computers", ""))
        install_at = request.form.get("install_at")
        defer_hours = int(request.form.get("defer_hours") or 0)
        bundle_path = resolve_repo_path(request.form.get("bundle_path"), DATA_DIR / "incoming" / "offline-bundle")
        if not computers or not install_at:
            flash("Dağıtım için bilgisayar listesi ve kurulum zamanı zorunlu.", "error")
            return redirect(url_for("actions"))
        ps = (
            f"Import-Module {quote_ps(str(MODULE_PATH))}; "
            f"Install-WuoOfflineBundle -BundlePath {quote_ps(str(bundle_path))} "
            f"-ComputerName @({','.join(quote_ps(c) for c in computers)}) "
            f"-InstallAt {quote_ps(install_at)} -DeferHours {defer_hours}"
        )
        job_id = run_job("deploy", ps)
        flash(f"Dağıtım işi çalıştırıldı: #{job_id}", "success")
        return redirect(url_for("dashboard"))

    @app.get("/jobs/<int:job_id>")
    def job_detail(job_id: int):
        job = query_one("SELECT * FROM jobs WHERE id = ?", (job_id,))
        return render_template("job_detail.html", job=job)

    return app


def init_db() -> None:
    with sqlite3.connect(DB_PATH) as con:
        con.executescript(
            """
            CREATE TABLE IF NOT EXISTS jobs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL,
                command TEXT NOT NULL,
                status TEXT NOT NULL,
                return_code INTEGER,
                stdout TEXT,
                stderr TEXT,
                started_at TEXT NOT NULL,
                finished_at TEXT
            );
            CREATE TABLE IF NOT EXISTS computers (
                computer_name TEXT PRIMARY KEY,
                product TEXT,
                build_number TEXT,
                architecture TEXT,
                scanned_at TEXT,
                installed_count INTEGER DEFAULT 0,
                missing_count INTEGER DEFAULT 0
            );
            CREATE TABLE IF NOT EXISTS missing_updates (
                computer_name TEXT NOT NULL,
                kb TEXT NOT NULL,
                title TEXT,
                file_name TEXT,
                PRIMARY KEY (computer_name, kb)
            );
            """
        )


def get_connection() -> sqlite3.Connection:
    con = sqlite3.connect(DB_PATH)
    con.row_factory = sqlite3.Row
    return con


def query_db(sql: str, params: tuple[Any, ...] = ()) -> list[sqlite3.Row]:
    with get_connection() as con:
        return con.execute(sql, params).fetchall()


def query_one(sql: str, params: tuple[Any, ...] = ()) -> sqlite3.Row | None:
    rows = query_db(sql, params)
    return rows[0] if rows else None


def run_job(kind: str, ps_command: str) -> int:
    command = [get_powershell(), "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", ps_command]
    return run_process_job(kind, command)


def run_process_job(kind: str, command: list[str]) -> int:
    started = utc_now()
    command_text = " ".join(shlex.quote(part) for part in command)
    with get_connection() as con:
        cur = con.execute(
            "INSERT INTO jobs(kind, command, status, started_at) VALUES (?, ?, ?, ?)",
            (kind, command_text, "running", started),
        )
        job_id = int(cur.lastrowid)

    completed = subprocess.run(command, capture_output=True, text=True, check=False)
    status = "success" if completed.returncode == 0 else "failed"
    with get_connection() as con:
        con.execute(
            """
            UPDATE jobs
            SET status = ?, return_code = ?, stdout = ?, stderr = ?, finished_at = ?
            WHERE id = ?
            """,
            (status, completed.returncode, completed.stdout, completed.stderr, utc_now(), job_id),
        )
    return job_id


def refresh_scan_results(path: Path) -> None:
    if not path.exists():
        return
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    with get_connection() as con:
        for computer in data.get("computers", []):
            os_info = computer.get("OperatingSystem", {})
            computer_name = computer.get("ComputerName")
            missing_updates = computer.get("MissingUpdates", [])
            con.execute(
                """
                INSERT INTO computers(computer_name, product, build_number, architecture, scanned_at, installed_count, missing_count)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(computer_name) DO UPDATE SET
                    product = excluded.product,
                    build_number = excluded.build_number,
                    architecture = excluded.architecture,
                    scanned_at = excluded.scanned_at,
                    installed_count = excluded.installed_count,
                    missing_count = excluded.missing_count
                """,
                (
                    computer_name,
                    os_info.get("Product"),
                    os_info.get("BuildNumber"),
                    os_info.get("Architecture"),
                    computer.get("ScannedAt"),
                    len(computer.get("InstalledKb", [])),
                    len(missing_updates),
                ),
            )
            con.execute("DELETE FROM missing_updates WHERE computer_name = ?", (computer_name,))
            for update in missing_updates:
                kb_ids = update.get("KbArticleIds", [])
                kb = kb_ids[0] if kb_ids else update.get("UpdateId")
                con.execute(
                    "INSERT OR REPLACE INTO missing_updates(computer_name, kb, title, file_name) VALUES (?, ?, ?, ?)",
                    (computer_name, kb, update.get("Title"), None),
                )


def refresh_manifest(path: Path) -> None:
    if not path.exists():
        return
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    with get_connection() as con:
        con.execute("DELETE FROM missing_updates")
        for item in data.get("perComputer", []):
            computer = item.get("computerName")
            missing = item.get("missingUpdates", [])
            con.execute("UPDATE computers SET missing_count = ? WHERE computer_name = ?", (len(missing), computer))
            for update in missing:
                con.execute(
                    "INSERT OR REPLACE INTO missing_updates(computer_name, kb, title, file_name) VALUES (?, ?, ?, ?)",
                    (computer, update.get("kb"), update.get("title"), update.get("fileName")),
                )


def load_summary() -> dict[str, int]:
    with get_connection() as con:
        computers = con.execute("SELECT COUNT(*) FROM computers").fetchone()[0]
        missing = con.execute("SELECT COUNT(*) FROM missing_updates").fetchone()[0]
        failed_jobs = con.execute("SELECT COUNT(*) FROM jobs WHERE status = 'failed'").fetchone()[0]
        jobs = con.execute("SELECT COUNT(*) FROM jobs").fetchone()[0]
    return {"computers": computers, "missing": missing, "failed_jobs": failed_jobs, "jobs": jobs}


def parse_lines(value: str) -> list[str]:
    return [line.strip() for line in value.replace(",", "\n").splitlines() if line.strip()]


def resolve_repo_path(value: str | None, default: Path | None) -> Path:
    raw = value.strip() if value else ""
    path = Path(raw) if raw else default
    if path is None:
        raise ValueError("Path value is required.")
    return path if path.is_absolute() else ROOT / path


def quote_ps(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"
