#!/usr/bin/env python3
"""
FreeWindowNext Local Nightly Log Review & Catch-Up Analyzer (B6)
- Reads ~/.freewindow/logs/YYYY-MM-DD.jsonl
- Generates structured daily usage & optimization suggestions in ~/.freewindow/reports/YYYY-MM-DD.{md,json} (0600)
- Idempotent catch-up: if Mac was asleep/lid-closed on a workday evening, next wake/login catches up missed workdays
  without re-running already processed dates.
- NEVER modifies any source code or app configuration automatically!
"""

import argparse
import collections
import datetime
import json
import os
import pathlib
import subprocess
import sys
import urllib.error
import urllib.request

BASE_DIR = pathlib.Path.home() / ".freewindow"
LOGS_DIR = BASE_DIR / "logs"
REPORTS_DIR = BASE_DIR / "reports"
CONFIG_FILE = BASE_DIR / "next-config.json"
STATE_FILE = REPORTS_DIR / ".processed_dates.json"


def secure_write(path: pathlib.Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(content, encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(path)
    os.chmod(path, 0o600)


def load_processed() -> set:
    if not STATE_FILE.exists():
        return set()
    try:
        data = json.loads(STATE_FILE.read_text(encoding="utf-8"))
        return set(data.get("processed_dates", []))
    except Exception:
        return set()


def save_processed(dates: set) -> None:
    secure_write(STATE_FILE, json.dumps({"processed_dates": sorted(dates)}, indent=2, ensure_ascii=False) + "\n")


def load_config() -> dict:
    if not CONFIG_FILE.exists():
        return {}
    try:
        return json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {}


def parse_jsonl(log_path: pathlib.Path) -> list:
    records = []
    if not log_path.exists():
        return records
    for line in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            records.append(json.loads(line))
        except Exception:
            continue
    return records


def summarize_records(day_str: str, records: list) -> dict:
    event_counts = collections.Counter()
    task_tags = collections.Counter()
    apps_targeted = collections.Counter()
    for r in records:
        ev = r.get("event", "unknown")
        event_counts[ev] += 1
        tag = r.get("task_tag")
        if tag:
            task_tags[tag] += 1
        payload = r.get("payload") or {}
        app = payload.get("app") or payload.get("target_app")
        if app:
            apps_targeted[app] += 1

    active_used = len(records) >= 3
    suggestions = []
    if not active_used:
        suggestions.append("当日日志记录极少，请检查 FreeWindowNext 是否正常开机启动或存在使用摩擦。")
    if event_counts["hotkey_conflict"] > 0:
        suggestions.append("检测到快捷键冲突事件，建议在偏好设置检查冲突热键。")
    if event_counts["break_escape"] >= 2:
        suggestions.append(f"当日紧急退出强制休息 {event_counts['break_escape']} 次，可评估是否调整专注时长或提前善用 15 秒推迟按钮。")
    if event_counts["pre_break_snooze"] >= 3:
        suggestions.append(f"当日推迟休息 {event_counts['pre_break_snooze']} 次，说明 45 分钟周期或开会检测可能偏敏感，可复盘具体时段。")
    if event_counts["posture_alert"] >= 3:
        suggestions.append(f"当日坐姿/距离提醒 {event_counts['posture_alert']} 次，建议检查外接显示器高度或重新校准标准坐姿。")
    if not suggestions:
        suggestions.append("当日运行平稳，窗口切换与自动番茄钟节奏健康，继续保持。")

    return {
        "date": day_str,
        "total_events": len(records),
        "actually_used": active_used,
        "event_counts": dict(event_counts),
        "top_task_tags": task_tags.most_common(5),
        "top_window_apps": apps_targeted.most_common(5),
        "local_suggestions": suggestions,
        "auto_code_changes_applied": False,
    }


def read_keychain_api_key() -> str:
    try:
        res = subprocess.run(
            ["security", "find-generic-password", "-s", "com.freewindow.next", "-a", "openai_api_key", "-w"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if res.returncode == 0:
            return (res.stdout or "").strip()
    except Exception:
        pass
    return ""


def optional_openai_review(summary: dict, cfg: dict) -> tuple:
    api_key = (cfg.get("openAIApiKey") or read_keychain_api_key() or os.environ.get("OPENAI_API_KEY") or "").strip()
    if not api_key:
        return None, False
    base = (cfg.get("openAIBaseURL") or "https://api.openai.com/v1").rstrip("/")
    model = cfg.get("openAIModel") or "gpt-4o-mini"
    payload = {
        "model": model,
        "temperature": 0.3,
        "max_tokens": 220,
        "messages": [
            {
                "role": "system",
                "content": "你是 FreeWindow 本地日报分析师。基于以下脱敏统计 JSON，给出 3 条以内具体可行的次日优化建议（供用户确认后再执行，绝不自动改动代码）。",
            },
            {"role": "user", "content": json.dumps(summary, ensure_ascii=False)},
        ],
    }
    req = urllib.request.Request(
        f"{base}/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {api_key}"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=8) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            text = data["choices"][0]["message"]["content"].strip()
            return text, True
    except Exception:
        return None, False


def send_macos_notification(title: str, subtitle: str) -> None:
    if sys.platform != "darwin":
        return
    script = f'display notification "{subtitle}" with title "{title}"'
    try:
        subprocess.run(["osascript", "-e", script], check=False, timeout=5, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        pass


def target_dates_to_process(today: datetime.date, processed: set, force_date: str = None) -> list:
    if force_date:
        return [force_date]
    candidates = []
    # Check today (if workday and log exists) + previous 3 days (catch up missed workdays after lid-closed sleep)
    for delta in range(3, -1, -1):
        d = today - datetime.timedelta(days=delta)
        if d.weekday() >= 5:  # skip Sat/Sun
            continue
        ds = d.isoformat()
        if ds in processed:
            continue
        # Only process today automatically if >= 21:00 or log exists and delta > 0
        now_hour = datetime.datetime.now().hour
        if delta == 0 and now_hour < 21:
            continue
        if (LOGS_DIR / f"{ds}.jsonl").exists():
            candidates.append(ds)
    return candidates


def main() -> int:
    parser = argparse.ArgumentParser(description="FreeWindowNext nightly log analyzer")
    parser.add_argument("--date", help="Process a specific YYYY-MM-DD date")
    parser.add_argument("--no-notify", action="store_true", help="Skip macOS notification")
    args = parser.parse_args()

    REPORTS_DIR.mkdir(parents=True, exist_ok=True)
    processed = load_processed()
    cfg = load_config()
    today = datetime.date.today()

    dates = target_dates_to_process(today, processed, force_date=args.date)
    if not dates:
        print(json.dumps({"status": "noop", "reason": "no_unprocessed_workday_logs", "processed_count": len(processed)}))
        return 0

    results = []
    for ds in dates:
        if ds in processed and not args.date:
            continue
        log_path = LOGS_DIR / f"{ds}.jsonl"
        records = parse_jsonl(log_path)
        summary = summarize_records(ds, records)
        ai_text, used_ai = optional_openai_review(summary, cfg)
        summary["ai_review_used"] = used_ai
        if ai_text:
            summary["ai_suggestions"] = ai_text

        md_lines = [
            f"# FreeWindow 日报与优化建议（{ds}）",
            "",
            f"- **是否真在用**：{'是' if summary['actually_used'] else '否（记录不足）'}（共 {summary['total_events']} 条事件）",
            f"- **任务标签**：{', '.join(f'{k}({v})' for k, v in summary['top_task_tags']) or '无'}",
            f"- **高频窗口应用**：{', '.join(f'{k}({v})' for k, v in summary['top_window_apps']) or '无'}",
            f"- **关键事件统计**：`{json.dumps(summary['event_counts'], ensure_ascii=False)}`",
            "",
            "## 待次日用户确认的优化建议（未自动改代码）",
        ]
        for s in summary["local_suggestions"]:
            md_lines.append(f"- {s}")
        if ai_text:
            md_lines.extend(["", "## AI 补充建议", ai_text])

        md_path = REPORTS_DIR / f"{ds}.md"
        json_path = REPORTS_DIR / f"{ds}.json"
        secure_write(md_path, "\n".join(md_lines) + "\n")
        secure_write(json_path, json.dumps(summary, indent=2, ensure_ascii=False) + "\n")

        processed.add(ds)
        results.append({"date": ds, "events": len(records), "used_ai": used_ai, "report": str(md_path)})
        if not args.no_notify:
            send_macos_notification("FreeWindow 晚间日报已生成", f"{ds} 共 {len(records)} 条事件，请次日确认优化建议")

    save_processed(processed)
    print(json.dumps({"status": "ok", "generated": results}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
