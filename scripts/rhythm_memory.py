#!/usr/bin/env python3
"""
FreeWindowNext Cross-Day Personal Rhythm Memory Builder (7-30 days)
- Reads ~/.freewindow/logs/YYYY-MM-DD.jsonl across the recent N-day window
- Aggregates:
  1) Best deep-focus hours
  2) High-frequency interruption sources & peak hours (for behavioral acceptance)
  3) Posture / sedentary risk hours
  4) Real project time bill grouped by automatic task tags
- Calls TokenLink hy4 (reasoning_effort=no_think, direct without proxy) with deterministic
  local rule fallback to produce rolling ~/.freewindow/rhythm-memory.json and .md (0600).
- Supports --dry-run (prints full JSON without writing files or telemetry).
"""

import argparse
import collections
import datetime
import json
import os
import pathlib
import re
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import memory_integrations  # noqa: E402

BASE_DIR = pathlib.Path.home() / ".freewindow"
LOGS_DIR = BASE_DIR / "logs"
CONFIG_FILE = BASE_DIR / "next-config.json"
MEMORY_JSON_FILE = BASE_DIR / "rhythm-memory.json"
MEMORY_MD_FILE = BASE_DIR / "rhythm-memory.md"

RHYTHM_AI_MAX_TOKENS = 1024
RHYTHM_AI_TIMEOUT_SECONDS = 25
FULL_FOCUS_THRESHOLD_SECONDS = 2695

CYCLE_CLOSING_EVENTS = {
    "break_started",
    "auto_reset_natural_break",
    "app_terminated",
}
SWITCH_EVENTS = {
    "window_snap",
    "focus_other_display",
    "quick_switch_opened",
    "quick_switch_pick",
    "quick_switch_cancelled",
}
IM_APP_KEYWORDS = (
    "wecom",
    "wework",
    "企业微信",
    "slack",
    "feishu",
    "飞书",
    "lark",
    "dingtalk",
    "钉钉",
    "wechat",
    "微信",
    "outlook",
    "mail",
    "邮件",
)


def secure_write(path: pathlib.Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(content, encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(path)
    os.chmod(path, 0o600)


def load_config(config_file: pathlib.Path = CONFIG_FILE) -> dict:
    if not config_file.exists():
        return {}
    try:
        return json.loads(config_file.read_text(encoding="utf-8"))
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
            rec = json.loads(line)
            if isinstance(rec, dict):
                records.append(rec)
        except Exception:
            continue
    return records


def append_jsonl_event(
    event: str,
    payload: dict,
    task_tag: str = "常规专注",
    logs_dir: pathlib.Path = LOGS_DIR,
    now: Optional[datetime.datetime] = None,
) -> None:
    now_local = now or datetime.datetime.now().astimezone()
    day_str = now_local.strftime("%Y-%m-%d")
    logs_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(logs_dir, 0o700)
    log_path = logs_dir / f"{day_str}.jsonl"
    record = {
        "event": event,
        "memory_hub_ready": True,
        "payload": {str(k): str(v) for k, v in payload.items()},
        "source": "freewindow-next",
        "task_tag": task_tag,
        "ts": now_local.isoformat(timespec="milliseconds"),
    }
    line = json.dumps(record, ensure_ascii=False, sort_keys=True) + "\n"
    flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND
    fd = os.open(str(log_path), flags, 0o600)
    try:
        os.write(fd, line.encode("utf-8"))
    finally:
        os.close(fd)
    os.chmod(log_path, 0o600)


def _safe_int(val: Any, default: int = 0) -> int:
    try:
        return int(float(val))
    except Exception:
        return default


def _parse_app_seconds(raw: Any) -> Dict[str, int]:
    if not raw:
        return {}
    if isinstance(raw, dict):
        parsed = {str(k): _safe_int(v) for k, v in raw.items() if _safe_int(v) > 0}
        return memory_integrations.strip_e2e_noise_from_app_map(parsed)
    if isinstance(raw, str):
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                cleaned = {str(k): _safe_int(v) for k, v in parsed.items() if _safe_int(v) > 0}
                return memory_integrations.strip_e2e_noise_from_app_map(cleaned)
        except Exception:
            return {}
    return {}


def parse_iso_to_local(ts_str: Any) -> Optional[datetime.datetime]:
    """Python 3.9-compatible ISO-8601 parser supporting trailing 'Z' and explicit offsets."""
    if not ts_str or not isinstance(ts_str, str):
        return None
    s = ts_str.strip()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        dt = datetime.datetime.fromisoformat(s)
    except ValueError:
        return None
    if dt.tzinfo is None:
        return dt.astimezone()
    return dt.astimezone()


def _distribute_seconds_across_hours(
    end_dt: Optional[datetime.datetime],
    duration_seconds: int,
    fallback_hour: Optional[int],
) -> Dict[int, float]:
    """Distributes a completed focus interval [end_dt - duration, end_dt] across local hours."""
    if duration_seconds <= 0:
        return {}
    if end_dt is None:
        if fallback_hour is not None and 0 <= fallback_hour <= 23:
            return {fallback_hour: float(duration_seconds)}
        return {}
    # Cap span to 4 hours for defensive hygiene against bogus payloads
    clamped = min(duration_seconds, 4 * 3600)
    start_dt = end_dt - datetime.timedelta(seconds=clamped)
    buckets: Dict[int, float] = collections.defaultdict(float)
    cur = start_dt
    while cur < end_dt:
        next_hour = (cur.replace(minute=0, second=0, microsecond=0) + datetime.timedelta(hours=1))
        seg_end = min(end_dt, next_hour)
        delta = (seg_end - cur).total_seconds()
        if delta > 0:
            buckets[cur.hour] += delta
        cur = seg_end
    return dict(buckets)


def _parse_optional_bool(val: Any) -> Optional[bool]:
    if isinstance(val, bool):
        return val
    if val is None:
        return None
    s = str(val).strip().lower()
    if s in ("true", "1", "yes"):
        return True
    if s in ("false", "0", "no"):
        return False
    return None


def _is_entry_interim(entry: dict) -> bool:
    return _parse_optional_bool(entry.get("is_interim")) is True


def deduplicate_segment_entries(entries: List[dict]) -> List[dict]:
    """
    Deduplicates focus segment entries sharing the same non-empty `segment_id`.
    - Final (`is_interim=False`) always supersedes interim (`is_interim=True`).
    - Within the same finality, keeps the latest/longest record without summing interim durations.
    - Entries without `segment_id` remain untouched for full backward compatibility with legacy logs.
    """
    ordered: List[dict] = []
    idx_by_seg: Dict[str, int] = {}

    for raw in entries:
        if not isinstance(raw, dict):
            continue
        sec = max(0, _safe_int(raw.get("seconds"), 0))
        if sec <= 0:
            continue
        entry = dict(raw)
        entry["seconds"] = sec
        seg_id = str(entry.get("segment_id") or "").strip()
        if not seg_id:
            ordered.append(entry)
            continue

        entry["segment_id"] = seg_id
        incoming_interim = _is_entry_interim(entry)
        entry["is_interim"] = incoming_interim

        if seg_id not in idx_by_seg:
            idx_by_seg[seg_id] = len(ordered)
            ordered.append(entry)
            continue

        pos = idx_by_seg[seg_id]
        existing = ordered[pos]
        existing_interim = _is_entry_interim(existing)

        # If existing is already final and auto-tagged while incoming is a stale interim, keep existing
        if (not existing_interim) and incoming_interim and existing.get("auto_tagged"):
            continue

        merged = dict(existing)
        merged["seconds"] = max(existing["seconds"], sec)
        merged["is_interim"] = existing_interim and incoming_interim

        # Prefer incoming metadata when incoming is final, or existing was interim, or existing wasn't auto-tagged yet
        prefer_incoming = (
            (not incoming_interim)
            or existing_interim
            or (entry.get("auto_tagged") and not existing.get("auto_tagged"))
            or (sec >= existing["seconds"])
        )
        if prefer_incoming:
            inc_tag = str(entry.get("tag") or "").strip()
            if inc_tag and (inc_tag != "常规专注" or not merged.get("tag") or merged.get("tag") == "常规专注"):
                merged["tag"] = inc_tag
            if entry.get("auto_tagged"):
                merged["auto_tagged"] = True
            for field in ("canonical_task_id", "canonical_task_title", "canonical_project", "tag_match_source"):
                val = entry.get(field)
                if val:
                    merged[field] = val
            if entry.get("ts") is not None:
                merged["ts"] = entry["ts"]
            if entry.get("hour") is not None:
                merged["hour"] = entry["hour"]

        ordered[pos] = merged

    return ordered


def compute_day_task_segments(records: list) -> Tuple[List[dict], dict]:
    """
    Attributes deep-focus seconds to task tags for a single day without double counting.
    Supports:
    - Mid-focus incremental `auto_task_tagged` (`segment_id`, `is_interim=true`) + final (`is_interim=false`) deduplicated per `segment_id`
    - Legacy `auto_task_tagged` (without `segment_id`) before or right after (<=180s async) a cycle-closing event
    - Standalone `auto_task_tagged` with `duration_s`
    - Legacy cycle-closing / mid-cycle `task_tag` + `work_elapsed_s`
    - Isolates `comms_seconds` / `deep_focus_seconds` / `comms_mode_exited` so comms segments
      never pollute deep-focus task attribution while remaining 100% backward compatible.
    """
    entries: List[dict] = []
    entries_by_segment_id: Dict[str, dict] = {}
    active_segment_id: Optional[str] = None

    pending_auto_tag: Optional[str] = None
    pending_auto_ts: Optional[datetime.datetime] = None
    pending_auto_duration_s: int = 0
    pending_auto_hour: Optional[int] = None
    pending_auto_consumed: bool = False
    pending_canonical_id: Optional[str] = None
    pending_canonical_title: Optional[str] = None
    pending_canonical_project: Optional[str] = None
    pending_match_source: Optional[str] = None

    max_mid_elapsed = 0
    max_mid_tag = "常规专注"
    max_mid_ts: Optional[datetime.datetime] = None
    max_mid_hour: Optional[int] = None
    max_mid_auto = False
    max_mid_canonical_id: Optional[str] = None
    max_mid_canonical_title: Optional[str] = None
    max_mid_canonical_project: Optional[str] = None
    max_mid_match_source: Optional[str] = None
    comms_in_current_cycle = 0

    manual_overrides = 0
    auto_tag_events = 0

    def _reset_mid() -> None:
        nonlocal max_mid_elapsed, max_mid_tag, max_mid_ts, max_mid_hour, max_mid_auto
        nonlocal max_mid_canonical_id, max_mid_canonical_title, max_mid_canonical_project, max_mid_match_source
        max_mid_elapsed = 0
        max_mid_tag = "常规专注"
        max_mid_ts = None
        max_mid_hour = None
        max_mid_auto = False
        max_mid_canonical_id = None
        max_mid_canonical_title = None
        max_mid_canonical_project = None
        max_mid_match_source = None

    clean_records, _ = memory_integrations.filter_e2e_noise_records(records)
    for r in clean_records:
        ev = r.get("event", "")
        payload = r.get("payload") or {}
        dt = parse_iso_to_local(r.get("ts"))
        hour = dt.hour if dt is not None else None
        raw_tag = (r.get("task_tag") or "").strip() or "常规专注"

        if ev == "feature_overridden" and payload.get("feature") == "auto_task_tagger":
            manual_overrides += 1
            continue

        if ev == "comms_mode_exited":
            comms_in_current_cycle += max(0, _safe_int(payload.get("duration_s"), 0))
            continue

        if ev == "auto_task_tagged":
            auto_tag_events += 1
            tag = (payload.get("tag") or raw_tag).strip() or "常规专注"
            dur = max(0, _safe_int(payload.get("duration_s") or payload.get("work_elapsed_s"), 0))
            cid = (payload.get("canonical_task_id") or "").strip() or None
            ctitle = (payload.get("canonical_task_title") or "").strip() or None
            cproj = (payload.get("canonical_project") or "").strip() or None
            msrc = (payload.get("tag_match_source") or "").strip() or None
            seg_id = (payload.get("segment_id") or "").strip() or None
            is_interim = _parse_optional_bool(payload.get("is_interim")) is True

            # Segment-ID-aware path: strictly 1 entry per segment_id (interim + final never summed)
            if seg_id:
                if seg_id in entries_by_segment_id:
                    existing = entries_by_segment_id[seg_id]
                    existing_is_final = (existing.get("is_interim") is False)
                    if existing_is_final and existing.get("auto_tagged") and is_interim:
                        # Ignore stale interim arriving after final auto-tag for the same segment
                        continue
                    existing["seconds"] = max(existing["seconds"], dur)
                    if (not is_interim) or (not existing_is_final) or (not existing.get("auto_tagged")):
                        existing["tag"] = tag
                        existing["auto_tagged"] = True
                        if cid:
                            existing["canonical_task_id"] = cid
                        if ctitle:
                            existing["canonical_task_title"] = ctitle
                        if cproj:
                            existing["canonical_project"] = cproj
                        if msrc:
                            existing["tag_match_source"] = msrc
                    if not is_interim:
                        existing["is_interim"] = False
                        if active_segment_id == seg_id:
                            active_segment_id = None
                    if dt is not None and (existing["ts"] is None or dt >= existing["ts"]):
                        existing["ts"] = dt
                        existing["hour"] = hour
                else:
                    merged_seconds = max(dur, max_mid_elapsed) if active_segment_id is None else dur
                    if active_segment_id is None and max_mid_elapsed > 0:
                        _reset_mid()
                    entry = {
                        "tag": tag,
                        "seconds": merged_seconds,
                        "ts": dt,
                        "hour": hour,
                        "auto_tagged": True,
                        "segment_id": seg_id,
                        "is_interim": is_interim,
                        "canonical_task_id": cid,
                        "canonical_task_title": ctitle,
                        "canonical_project": cproj,
                        "tag_match_source": msrc,
                    }
                    entries.append(entry)
                    entries_by_segment_id[seg_id] = entry
                    if is_interim:
                        active_segment_id = seg_id
                continue

            # Legacy path without segment_id
            reattributed = False
            if entries and not entries[-1]["auto_tagged"]:
                last = entries[-1]
                close_in_time = (
                    dt is not None
                    and last["ts"] is not None
                    and abs((dt - last["ts"]).total_seconds()) <= 180
                )
                raw_last_elapsed = last.get("raw_work_elapsed_s", last["seconds"])
                close_in_dur = dur > 0 and (
                    abs(last["seconds"] - dur) <= 30 or abs(raw_last_elapsed - dur) <= 30
                )
                if close_in_time or close_in_dur:
                    last["tag"] = tag
                    last["auto_tagged"] = True
                    if cid:
                        last["canonical_task_id"] = cid
                    if ctitle:
                        last["canonical_task_title"] = ctitle
                    if cproj:
                        last["canonical_project"] = cproj
                    if msrc:
                        last["tag_match_source"] = msrc
                    reattributed = True
            if not reattributed:
                # Flush previous unconsumed standalone auto_task_tagged if any
                if pending_auto_tag and not pending_auto_consumed and pending_auto_duration_s > 0:
                    entries.append({
                        "tag": pending_auto_tag,
                        "seconds": pending_auto_duration_s,
                        "ts": pending_auto_ts,
                        "hour": pending_auto_hour,
                        "auto_tagged": True,
                        "canonical_task_id": pending_canonical_id,
                        "canonical_task_title": pending_canonical_title,
                        "canonical_project": pending_canonical_project,
                        "tag_match_source": pending_match_source,
                    })
                pending_auto_tag = tag
                pending_auto_ts = dt
                pending_auto_duration_s = dur
                pending_auto_hour = hour
                pending_auto_consumed = False
                pending_canonical_id = cid
                pending_canonical_title = ctitle
                pending_canonical_project = cproj
                pending_match_source = msrc
                if max_mid_elapsed > 0:
                    max_mid_tag = tag
                    max_mid_auto = True
                    max_mid_canonical_id = cid
                    max_mid_canonical_title = ctitle
                    max_mid_canonical_project = cproj
                    max_mid_match_source = msrc
            continue

        elapsed = max(0, _safe_int(payload.get("work_elapsed_s"), 0))
        if ev in CYCLE_CLOSING_EVENTS:
            if "deep_focus_seconds" in payload:
                deep_sec = max(0, _safe_int(payload.get("deep_focus_seconds"), 0))
            elif "comms_seconds" in payload:
                deep_sec = max(0, elapsed - max(0, _safe_int(payload.get("comms_seconds"), 0)))
            elif comms_in_current_cycle > 0 and elapsed > 0:
                deep_sec = max(0, elapsed - comms_in_current_cycle)
            else:
                deep_sec = elapsed

            closing_seg_id = (payload.get("segment_id") or "").strip() or active_segment_id
            explicit_auto = (payload.get("auto_tag") or "").strip()
            entry_cid = (payload.get("canonical_task_id") or "").strip() or None
            entry_ctitle = (payload.get("canonical_task_title") or "").strip() or None
            entry_cproj = (payload.get("canonical_project") or "").strip() or None
            entry_msrc = (payload.get("tag_match_source") or "").strip() or None

            has_explicit_comms_split = (
                "deep_focus_seconds" in payload
                or "comms_seconds" in payload
                or comms_in_current_cycle > 0
            )
            if closing_seg_id and closing_seg_id in entries_by_segment_id:
                existing = entries_by_segment_id[closing_seg_id]
                if deep_sec > 0:
                    existing["seconds"] = deep_sec if has_explicit_comms_split else max(existing["seconds"], deep_sec)
                elif has_explicit_comms_split:
                    existing["seconds"] = 0
                existing["raw_work_elapsed_s"] = elapsed
                existing["is_interim"] = False
                if dt is not None:
                    existing["ts"] = dt
                    existing["hour"] = hour
                if explicit_auto:
                    existing["tag"] = explicit_auto
                    existing["auto_tagged"] = True
                elif existing["tag"] == "常规专注" and raw_tag != "常规专注":
                    existing["tag"] = raw_tag
                if entry_cid:
                    existing["canonical_task_id"] = entry_cid
                if entry_ctitle:
                    existing["canonical_task_title"] = entry_ctitle
                if entry_cproj:
                    existing["canonical_project"] = entry_cproj
                if entry_msrc:
                    existing["tag_match_source"] = entry_msrc
            elif deep_sec > 0:
                if explicit_auto:
                    chosen_tag = explicit_auto
                    is_auto = True
                elif pending_auto_tag and not pending_auto_consumed:
                    chosen_tag = pending_auto_tag
                    is_auto = True
                    entry_cid = entry_cid or pending_canonical_id
                    entry_ctitle = entry_ctitle or pending_canonical_title
                    entry_cproj = entry_cproj or pending_canonical_project
                    entry_msrc = entry_msrc or pending_match_source
                    pending_auto_consumed = True
                else:
                    chosen_tag = raw_tag
                    is_auto = (chosen_tag != "常规专注" and auto_tag_events > 0)
                new_entry = {
                    "tag": chosen_tag,
                    "seconds": deep_sec,
                    "raw_work_elapsed_s": elapsed,
                    "ts": dt,
                    "hour": hour,
                    "auto_tagged": is_auto,
                    "canonical_task_id": entry_cid,
                    "canonical_task_title": entry_ctitle,
                    "canonical_project": entry_cproj,
                    "tag_match_source": entry_msrc,
                }
                if closing_seg_id:
                    new_entry["segment_id"] = closing_seg_id
                    new_entry["is_interim"] = False
                    entries_by_segment_id[closing_seg_id] = new_entry
                entries.append(new_entry)

            active_segment_id = None
            _reset_mid()
            comms_in_current_cycle = 0
        else:
            if active_segment_id and active_segment_id in entries_by_segment_id:
                existing = entries_by_segment_id[active_segment_id]
                if elapsed > existing["seconds"]:
                    existing["seconds"] = elapsed
                    if dt is not None:
                        existing["ts"] = dt
                        existing["hour"] = hour
            elif elapsed > max_mid_elapsed:
                max_mid_elapsed = elapsed
                if pending_auto_tag and not pending_auto_consumed:
                    max_mid_tag = pending_auto_tag
                    max_mid_auto = True
                    max_mid_canonical_id = pending_canonical_id
                    max_mid_canonical_title = pending_canonical_title
                    max_mid_canonical_project = pending_canonical_project
                    max_mid_match_source = pending_match_source
                else:
                    max_mid_tag = raw_tag
                    max_mid_auto = False
                    max_mid_canonical_id = (payload.get("canonical_task_id") or "").strip() or None
                    max_mid_canonical_title = (payload.get("canonical_task_title") or "").strip() or None
                    max_mid_canonical_project = (payload.get("canonical_project") or "").strip() or None
                    max_mid_match_source = (payload.get("tag_match_source") or "").strip() or None
                max_mid_ts = dt
                max_mid_hour = hour

    mid_deep_sec = max(0, max_mid_elapsed - comms_in_current_cycle) if max_mid_elapsed > 0 else 0
    if mid_deep_sec > 0:
        entries.append({
            "tag": max_mid_tag,
            "seconds": mid_deep_sec,
            "raw_work_elapsed_s": max_mid_elapsed,
            "ts": max_mid_ts,
            "hour": max_mid_hour,
            "auto_tagged": max_mid_auto,
            "canonical_task_id": max_mid_canonical_id,
            "canonical_task_title": max_mid_canonical_title,
            "canonical_project": max_mid_canonical_project,
            "tag_match_source": max_mid_match_source,
        })
        if pending_auto_tag and not pending_auto_consumed and max_mid_tag == pending_auto_tag:
            pending_auto_consumed = True

    if pending_auto_tag and not pending_auto_consumed and pending_auto_duration_s > 0:
        entries.append({
            "tag": pending_auto_tag,
            "seconds": pending_auto_duration_s,
            "ts": pending_auto_ts,
            "hour": pending_auto_hour,
            "auto_tagged": True,
            "canonical_task_id": pending_canonical_id,
            "canonical_task_title": pending_canonical_title,
            "canonical_project": pending_canonical_project,
            "tag_match_source": pending_match_source,
        })

    entries = deduplicate_segment_entries(entries)

    stats = {
        "total_segments": len(entries),
        "auto_tagged_segments": sum(1 for e in entries if e["auto_tagged"]),
        "non_default_segments": sum(1 for e in entries if e["tag"] != "常规专注"),
        "canonical_matched_segments": sum(1 for e in entries if e.get("canonical_task_id")),
        "auto_tag_events": auto_tag_events,
        "manual_overrides": manual_overrides,
    }
    return entries, stats


def aggregate_task_time_bill(
    entries: List[dict],
    limit: int = 12,
    task_index: Optional[Dict[str, dict]] = None,
) -> List[dict]:
    """
    Aggregates focus seconds preferring canonical_task_id (resolved against Memory Hub task_index
    for authoritative title & project), falling back to the automatic tag when unmatched.
    Deduplicates entries sharing the same `segment_id` as defense-in-depth against double billing.
    """
    entries = deduplicate_segment_entries(entries)
    idx = task_index or {}
    alias_to_id: Dict[str, str] = {}
    for tid, meta in idx.items():
        alias_to_id[tid.lower()] = tid
        title_l = str(meta.get("title") or "").strip().lower()
        if title_l:
            alias_to_id[title_l] = tid
        for a in meta.get("aliases") or []:
            al = str(a).strip().lower()
            if al:
                alias_to_id[al] = tid

    buckets: Dict[Tuple[str, str], dict] = {}
    total_secs = 0

    for e in entries:
        sec = max(0, _safe_int(e.get("seconds"), 0))
        if sec <= 0:
            continue
        total_secs += sec

        raw_tag = (e.get("tag") or "").strip() or "常规专注"
        cid = (e.get("canonical_task_id") or "").strip() or None
        if not cid and raw_tag.lower() in alias_to_id:
            cid = alias_to_id[raw_tag.lower()]

        if cid:
            key = ("canonical", cid)
            mh = idx.get(cid)
            display_tag = (
                (mh.get("title") if mh else None)
                or (e.get("canonical_task_title") or "").strip()
                or raw_tag
            )
            project = (
                (mh.get("project") if mh else None)
                or (e.get("canonical_project") or "").strip()
                or None
            )
            if key not in buckets:
                buckets[key] = {
                    "tag": display_tag,
                    "seconds": 0,
                    "sessions": 0,
                    "canonical_task_id": cid,
                    "canonical_project": project,
                    "source": "memory_hub",
                }
            buckets[key]["seconds"] += sec
            buckets[key]["sessions"] += 1
        else:
            key = ("tag", raw_tag)
            if key not in buckets:
                buckets[key] = {
                    "tag": raw_tag,
                    "seconds": 0,
                    "sessions": 0,
                    "canonical_task_id": None,
                    "canonical_project": None,
                    "source": "auto_tag",
                }
            buckets[key]["seconds"] += sec
            buckets[key]["sessions"] += 1

    if total_secs <= 0:
        return []

    ranked = sorted(buckets.values(), key=lambda b: (-b["seconds"], b["tag"]))[:limit]
    bill: List[dict] = []
    for b in ranked:
        row: dict = {
            "tag": b["tag"],
            "minutes": round(b["seconds"] / 60.0, 1),
            "sessions": b["sessions"],
            "share_pct": round(b["seconds"] * 100.0 / total_secs, 1),
        }
        if b["canonical_task_id"]:
            row["canonical_task_id"] = b["canonical_task_id"]
        if b["canonical_project"]:
            row["canonical_project"] = b["canonical_project"]
        bill.append(row)
    return bill


FOUR_CATEGORY_SPECS = [
    ("deep_focus", "深度专注"),
    ("comms", "沟通协作"),
    ("meeting", "会议"),
    ("break", "休息"),
]
DEFAULT_MANDATORY_BREAK_SECONDS = 300
MIN_DAYTIME_NATURAL_BREAK_SECONDS = 300
MAX_DAYTIME_NATURAL_BREAK_SECONDS = 3600
MEETING_CLOSING_EVENTS = {
    "resumed_working",
    "break_started",
    "auto_reset_natural_break",
    "paused_away",
    "paused_dnd",
    "app_terminated",
    "post_meeting_capture",
}


def _intervals_overlap_or_near(
    a_start: datetime.datetime,
    a_end: datetime.datetime,
    b_start: datetime.datetime,
    b_end: datetime.datetime,
    tolerance_seconds: float = 90.0,
) -> bool:
    tol = datetime.timedelta(seconds=tolerance_seconds)
    return (a_start <= b_end + tol) and (b_start <= a_end + tol)


def _format_four_category_bill(
    seconds_by_key: Dict[str, int],
    sessions_by_key: Dict[str, int],
    breakdown: dict,
) -> dict:
    total_secs = sum(max(0, seconds_by_key.get(k, 0)) for k, _ in FOUR_CATEGORY_SPECS)
    categories: List[dict] = []
    by_key: Dict[str, dict] = {}
    for key, label in FOUR_CATEGORY_SPECS:
        sec = max(0, int(seconds_by_key.get(key, 0)))
        mins = round(sec / 60.0, 1)
        pct = round(sec * 100.0 / total_secs, 1) if total_secs > 0 else 0.0
        sess = max(0, int(sessions_by_key.get(key, 0)))
        row = {
            "key": key,
            "label": label,
            "seconds": sec,
            "minutes": mins,
            "share_pct": pct,
            "sessions": sess,
        }
        categories.append(row)
        by_key[key] = {
            "label": label,
            "seconds": sec,
            "minutes": mins,
            "share_pct": pct,
            "sessions": sess,
        }
    return {
        "total_seconds": total_secs,
        "total_minutes": round(total_secs / 60.0, 1),
        "categories": categories,
        "by_key": by_key,
        "breakdown": breakdown,
    }


def compute_day_four_category_bill(
    records: list,
    task_entries: Optional[List[dict]] = None,
) -> dict:
    """
    Aggregates a single day's events into four mutually-exclusive time categories:
    1. deep_focus (深度专注) — aligned with unpolluted deep-focus task segments
    2. comms (沟通协作) — `comms_mode_exited` + `post_break_buffer_ended`
    3. meeting (会议) — `post_meeting_capture` + non-overlapping `paused_meeting` spans
    4. break (休息) — mandatory `break_started`->{`break_completed`,`break_escape`} + daytime `auto_reset_natural_break`
    """
    if task_entries is None:
        task_entries, _ = compute_day_task_segments(records)

    deep_focus_seconds = sum(max(0, _safe_int(e.get("seconds"), 0)) for e in task_entries)
    deep_focus_sessions = sum(1 for e in task_entries if _safe_int(e.get("seconds"), 0) > 0)

    comms_mode_seconds = 0
    comms_mode_sessions = 0
    post_break_buffer_total_seconds = 0
    post_break_buffer_comms_seconds = 0
    post_break_buffer_sessions = 0
    post_break_buffer_early_returns = 0
    post_break_buffer_timeouts = 0
    comms_app_seconds: Dict[str, int] = collections.Counter()

    meeting_capture_seconds = 0
    meeting_capture_sessions = 0
    meeting_capture_intervals: List[Tuple[datetime.datetime, datetime.datetime]] = []

    paused_meeting_spans: List[Tuple[Optional[datetime.datetime], Optional[datetime.datetime], int]] = []
    open_meeting_start: Optional[datetime.datetime] = None

    mandatory_break_seconds = 0
    mandatory_break_sessions = 0
    natural_break_seconds = 0
    natural_break_sessions = 0
    open_break_start: Optional[datetime.datetime] = None
    open_break_expected_s: int = DEFAULT_MANDATORY_BREAK_SECONDS
    has_open_break = False

    for r in records:
        ev = r.get("event", "")
        payload = r.get("payload") or {}
        dt = parse_iso_to_local(r.get("ts"))

        # --- Comms & Post-break buffer ---
        if ev == "comms_mode_exited":
            dur = max(0, _safe_int(payload.get("duration_s"), 0))
            if dur > 0:
                comms_mode_seconds += dur
                comms_mode_sessions += 1
                app_map = _parse_app_seconds(payload.get("app_seconds"))
                if app_map:
                    for app_name, secs in app_map.items():
                        comms_app_seconds[app_name] += secs
                else:
                    app_name = (payload.get("app") or "").strip()
                    if app_name:
                        comms_app_seconds[app_name] += dur

        elif ev == "post_break_buffer_ended":
            dur = max(0, _safe_int(payload.get("duration_s"), 0))
            reason = (payload.get("reason") or "").strip()
            has_explicit_comms = "comms_seconds" in payload and str(payload.get("comms_seconds")).strip() != ""
            credited = max(0, _safe_int(payload.get("comms_seconds"), 0)) if has_explicit_comms else dur
            if dur > 0 or credited > 0:
                post_break_buffer_sessions += 1
                post_break_buffer_total_seconds += dur
                post_break_buffer_comms_seconds += credited
                if reason == "returned_to_work":
                    post_break_buffer_early_returns += 1
                elif reason == "timeout":
                    post_break_buffer_timeouts += 1

        # --- Meetings ---
        if ev == "post_meeting_capture":
            dur = max(0, _safe_int(payload.get("duration_s"), 0))
            if dur <= 0:
                dur = max(0, _safe_int(payload.get("duration_min"), 0) * 60)
            if dur > 0:
                meeting_capture_seconds += dur
                meeting_capture_sessions += 1
                if dt is not None:
                    start_dt = dt - datetime.timedelta(seconds=min(dur, 4 * 3600))
                    meeting_capture_intervals.append((start_dt, dt))

        if ev == "paused_meeting":
            if open_meeting_start is None and dt is not None:
                open_meeting_start = dt
        elif ev in MEETING_CLOSING_EVENTS and open_meeting_start is not None:
            if dt is not None:
                span = int(round((dt - open_meeting_start).total_seconds()))
                if 0 < span <= 4 * 3600:
                    paused_meeting_spans.append((open_meeting_start, dt, span))
            open_meeting_start = None

        # --- Breaks ---
        if ev == "break_started":
            has_open_break = True
            open_break_start = dt
            open_break_expected_s = max(60, _safe_int(payload.get("break_duration_s"), DEFAULT_MANDATORY_BREAK_SECONDS))
        elif ev == "break_completed":
            if has_open_break and open_break_start is not None and dt is not None:
                span = int(round((dt - open_break_start).total_seconds()))
                dur = span if 60 <= span <= 1800 else open_break_expected_s
            else:
                dur = open_break_expected_s if has_open_break else DEFAULT_MANDATORY_BREAK_SECONDS
            mandatory_break_seconds += dur
            mandatory_break_sessions += 1
            has_open_break = False
            open_break_start = None
        elif ev == "break_escape":
            rem = max(0, _safe_int(payload.get("remaining_s"), 0))
            if has_open_break and open_break_start is not None and dt is not None:
                span = int(round((dt - open_break_start).total_seconds()))
                dur = span if 0 <= span <= 1800 else max(0, open_break_expected_s - rem)
            else:
                base_s = open_break_expected_s if has_open_break else DEFAULT_MANDATORY_BREAK_SECONDS
                dur = max(0, base_s - rem)
            if dur > 0:
                mandatory_break_seconds += dur
                mandatory_break_sessions += 1
            has_open_break = False
            open_break_start = None
        elif ev == "auto_reset_natural_break":
            paused_s = max(0, _safe_int(payload.get("paused_s"), 0))
            if MIN_DAYTIME_NATURAL_BREAK_SECONDS <= paused_s <= MAX_DAYTIME_NATURAL_BREAK_SECONDS:
                natural_break_seconds += paused_s
                natural_break_sessions += 1

    meeting_paused_fallback_seconds = 0
    meeting_paused_fallback_sessions = 0
    for s_dt, e_dt, span in paused_meeting_spans:
        overlaps = False
        if s_dt is not None and e_dt is not None:
            for c_start, c_end in meeting_capture_intervals:
                if _intervals_overlap_or_near(s_dt, e_dt, c_start, c_end):
                    overlaps = True
                    break
        if not overlaps:
            meeting_paused_fallback_seconds += span
            meeting_paused_fallback_sessions += 1

    comms_seconds = comms_mode_seconds + post_break_buffer_comms_seconds
    comms_sessions = comms_mode_sessions + (post_break_buffer_sessions if post_break_buffer_comms_seconds > 0 else 0)
    meeting_seconds = meeting_capture_seconds + meeting_paused_fallback_seconds
    meeting_sessions = meeting_capture_sessions + meeting_paused_fallback_sessions
    break_seconds = mandatory_break_seconds + natural_break_seconds
    break_sessions = mandatory_break_sessions + natural_break_sessions

    top_comms_apps = [
        [name, round(secs / 60.0, 1)]
        for name, secs in comms_app_seconds.most_common(6)
        if secs > 0
    ]

    breakdown = {
        "comms_mode_seconds": comms_mode_seconds,
        "comms_mode_minutes": round(comms_mode_seconds / 60.0, 1),
        "comms_mode_sessions": comms_mode_sessions,
        "post_break_buffer_total_seconds": post_break_buffer_total_seconds,
        "post_break_buffer_minutes": round(post_break_buffer_total_seconds / 60.0, 1),
        "post_break_buffer_comms_seconds": post_break_buffer_comms_seconds,
        "post_break_buffer_comms_minutes": round(post_break_buffer_comms_seconds / 60.0, 1),
        "post_break_buffer_sessions": post_break_buffer_sessions,
        "post_break_buffer_early_returns": post_break_buffer_early_returns,
        "post_break_buffer_timeouts": post_break_buffer_timeouts,
        "top_comms_apps": top_comms_apps,
        "comms_app_seconds": dict(comms_app_seconds),
        "meeting_capture_seconds": meeting_capture_seconds,
        "meeting_capture_minutes": round(meeting_capture_seconds / 60.0, 1),
        "meeting_paused_fallback_seconds": meeting_paused_fallback_seconds,
        "meeting_paused_fallback_minutes": round(meeting_paused_fallback_seconds / 60.0, 1),
        "mandatory_break_seconds": mandatory_break_seconds,
        "mandatory_break_minutes": round(mandatory_break_seconds / 60.0, 1),
        "natural_break_seconds": natural_break_seconds,
        "natural_break_minutes": round(natural_break_seconds / 60.0, 1),
    }

    return _format_four_category_bill(
        seconds_by_key={
            "deep_focus": deep_focus_seconds,
            "comms": comms_seconds,
            "meeting": meeting_seconds,
            "break": break_seconds,
        },
        sessions_by_key={
            "deep_focus": deep_focus_sessions,
            "comms": comms_sessions,
            "meeting": meeting_sessions,
            "break": break_sessions,
        },
        breakdown=breakdown,
    )


def aggregate_four_category_time_bill(day_bills: List[dict]) -> dict:
    """Sums daily four-category bills cleanly across a multi-day window."""
    seconds_by_key = {k: 0 for k, _ in FOUR_CATEGORY_SPECS}
    sessions_by_key = {k: 0 for k, _ in FOUR_CATEGORY_SPECS}
    comms_mode_seconds = 0
    comms_mode_sessions = 0
    post_break_buffer_total_seconds = 0
    post_break_buffer_comms_seconds = 0
    post_break_buffer_sessions = 0
    post_break_buffer_early_returns = 0
    post_break_buffer_timeouts = 0
    meeting_capture_seconds = 0
    meeting_paused_fallback_seconds = 0
    mandatory_break_seconds = 0
    natural_break_seconds = 0
    comms_app_seconds: Dict[str, int] = collections.Counter()

    for b in day_bills:
        if not isinstance(b, dict):
            continue
        by_key = b.get("by_key") or {}
        for k, _ in FOUR_CATEGORY_SPECS:
            entry = by_key.get(k) or {}
            seconds_by_key[k] += max(0, _safe_int(entry.get("seconds"), 0))
            sessions_by_key[k] += max(0, _safe_int(entry.get("sessions"), 0))
        bd = b.get("breakdown") or {}
        comms_mode_seconds += max(0, _safe_int(bd.get("comms_mode_seconds"), 0))
        comms_mode_sessions += max(0, _safe_int(bd.get("comms_mode_sessions"), 0))
        post_break_buffer_total_seconds += max(0, _safe_int(bd.get("post_break_buffer_total_seconds"), 0))
        post_break_buffer_comms_seconds += max(0, _safe_int(bd.get("post_break_buffer_comms_seconds"), 0))
        post_break_buffer_sessions += max(0, _safe_int(bd.get("post_break_buffer_sessions"), 0))
        post_break_buffer_early_returns += max(0, _safe_int(bd.get("post_break_buffer_early_returns"), 0))
        post_break_buffer_timeouts += max(0, _safe_int(bd.get("post_break_buffer_timeouts"), 0))
        meeting_capture_seconds += max(0, _safe_int(bd.get("meeting_capture_seconds"), 0))
        meeting_paused_fallback_seconds += max(0, _safe_int(bd.get("meeting_paused_fallback_seconds"), 0))
        mandatory_break_seconds += max(0, _safe_int(bd.get("mandatory_break_seconds"), 0))
        natural_break_seconds += max(0, _safe_int(bd.get("natural_break_seconds"), 0))
        for app_name, secs in (bd.get("comms_app_seconds") or {}).items():
            if _safe_int(secs, 0) > 0:
                comms_app_seconds[str(app_name)] += _safe_int(secs, 0)

    top_comms_apps = [
        [name, round(secs / 60.0, 1)]
        for name, secs in comms_app_seconds.most_common(6)
        if secs > 0
    ]
    breakdown = {
        "comms_mode_seconds": comms_mode_seconds,
        "comms_mode_minutes": round(comms_mode_seconds / 60.0, 1),
        "comms_mode_sessions": comms_mode_sessions,
        "post_break_buffer_total_seconds": post_break_buffer_total_seconds,
        "post_break_buffer_minutes": round(post_break_buffer_total_seconds / 60.0, 1),
        "post_break_buffer_comms_seconds": post_break_buffer_comms_seconds,
        "post_break_buffer_comms_minutes": round(post_break_buffer_comms_seconds / 60.0, 1),
        "post_break_buffer_sessions": post_break_buffer_sessions,
        "post_break_buffer_early_returns": post_break_buffer_early_returns,
        "post_break_buffer_timeouts": post_break_buffer_timeouts,
        "top_comms_apps": top_comms_apps,
        "comms_app_seconds": dict(comms_app_seconds),
        "meeting_capture_seconds": meeting_capture_seconds,
        "meeting_capture_minutes": round(meeting_capture_seconds / 60.0, 1),
        "meeting_paused_fallback_seconds": meeting_paused_fallback_seconds,
        "meeting_paused_fallback_minutes": round(meeting_paused_fallback_seconds / 60.0, 1),
        "mandatory_break_seconds": mandatory_break_seconds,
        "mandatory_break_minutes": round(mandatory_break_seconds / 60.0, 1),
        "natural_break_seconds": natural_break_seconds,
        "natural_break_minutes": round(natural_break_seconds / 60.0, 1),
    }
    return _format_four_category_bill(seconds_by_key, sessions_by_key, breakdown)


def render_four_category_markdown_lines(bill: Optional[dict]) -> List[str]:
    if not bill or bill.get("total_seconds", 0) <= 0:
        return ["- 暂无可归类的四分类时间记录。"]
    lines = [
        "| 类别 | 时长（分钟） | 段数/次数 | 占比 |",
        "|---|---:|---:|---:|",
    ]
    for row in bill.get("categories") or []:
        lines.append(
            f"| {row['label']} | {row['minutes']} | {row['sessions']} | {row['share_pct']}% |"
        )
    bd = bill.get("breakdown") or {}
    notes = []
    if bd.get("comms_mode_sessions", 0) > 0 or bd.get("post_break_buffer_sessions", 0) > 0:
        comms_detail = (
            f"沟通协作拆分：全天沟通态 {bd.get('comms_mode_minutes', 0)}m（{bd.get('comms_mode_sessions', 0)} 次）"
            f" + 休后清消息缓冲 {bd.get('post_break_buffer_comms_minutes', 0)}m"
            f"（缓冲触发 {bd.get('post_break_buffer_sessions', 0)} 次，2m 回归提前切入 {bd.get('post_break_buffer_early_returns', 0)} 次 / 满 10m 切换 {bd.get('post_break_buffer_timeouts', 0)} 次）"
        )
        top_apps = bd.get("top_comms_apps") or []
        if top_apps:
            comms_detail += "；主要沟通应用：" + ", ".join(f"{n}({m}m)" for n, m in top_apps[:4])
        notes.append(comms_detail)
    if bd.get("mandatory_break_minutes", 0) > 0 or bd.get("natural_break_minutes", 0) > 0:
        notes.append(
            f"休息拆分：强制离屏休息 {bd.get('mandatory_break_minutes', 0)}m + 自然离席休息 {bd.get('natural_break_minutes', 0)}m"
        )
    for n in notes:
        lines.append(f"- {n}")
    return lines


def format_hour_slot(hour: int) -> str:
    return f"{hour:02d}:00-{(hour + 1) % 24:02d}:00"


def format_hour_list(hours: List[int]) -> str:
    if not hours:
        return "暂无明显高峰"
    return "、".join(format_hour_slot(h) for h in sorted(hours))


def _normalize_interrupt_source(event: str, payload: dict) -> str:
    if event == "paused_meeting":
        reason = (payload.get("reason") or "meeting").strip()
        front_app = (payload.get("front_app") or "").strip()
        if reason in ("mic", "mic_sustained", "mic_with_meeting_window"):
            return f"会议/占麦({reason})"
        if front_app:
            return f"会议({front_app})"
        return f"会议({reason})"
    if event == "paused_away":
        return "离席中断"
    if event == "break_escape":
        return "提前退出强制休息"
    if event == "pre_break_snooze":
        return "推迟休息"
    if event == "quick_switch_cancelled":
        return "切窗犹豫取消"
    return event


def aggregate_rhythm_window(
    logs_dir: pathlib.Path = LOGS_DIR,
    days: int = 14,
    end_date: Optional[datetime.date] = None,
    memory_hub_tasks_file: Optional[pathlib.Path] = None,
) -> dict:
    window_days = max(1, min(90, int(days)))
    ref_end = end_date or datetime.datetime.now().astimezone().date()
    ref_start = ref_end - datetime.timedelta(days=window_days - 1)
    task_index = memory_integrations.load_memory_hub_task_index(tasks_file=memory_hub_tasks_file)
    active_tasks_count = len(memory_integrations.load_memory_hub_tasks(tasks_file=memory_hub_tasks_file))

    hour_focus_seconds: Dict[int, float] = collections.defaultdict(float)
    hour_full_cycles: Dict[int, int] = collections.defaultdict(int)
    hour_switches: Dict[int, int] = collections.defaultdict(int)
    hour_app_switches: Dict[int, float] = collections.defaultdict(float)
    hour_interrupt_weight: Dict[int, float] = collections.defaultdict(float)
    hour_interrupt_raw: Dict[int, int] = collections.defaultdict(int)
    hour_posture_alerts: Dict[int, int] = collections.defaultdict(int)
    hour_sedentary_score: Dict[int, int] = collections.defaultdict(int)

    interrupt_source_counts: Dict[str, int] = collections.Counter()
    interrupt_source_hours: Dict[str, Dict[int, int]] = collections.defaultdict(collections.Counter)
    posture_issue_counts: Dict[str, int] = collections.Counter()
    total_app_seconds: Dict[str, int] = collections.Counter()
    total_app_switch_pairs: Dict[str, int] = collections.Counter()
    total_single_screen_app_switches = 0
    total_cross_screen_switches = 0
    filtered_e2e_records = 0

    all_task_entries: List[dict] = []
    day_four_bills: List[dict] = []
    agg_auto_stats = {
        "total_segments": 0,
        "auto_tagged_segments": 0,
        "non_default_segments": 0,
        "canonical_matched_segments": 0,
        "auto_tag_events": 0,
        "manual_overrides": 0,
    }

    analyzed_dates: List[str] = []
    total_events = 0
    total_full_cycles = 0

    for offset in range(window_days):
        d = ref_start + datetime.timedelta(days=offset)
        ds = d.isoformat()
        log_path = logs_dir / f"{ds}.jsonl"
        if not log_path.exists():
            continue
        raw_records = parse_jsonl(log_path)
        records, day_filtered_e2e = memory_integrations.filter_e2e_noise_records(raw_records)
        filtered_e2e_records += day_filtered_e2e
        if not records:
            continue
        analyzed_dates.append(ds)
        total_events += len(records)

        day_entries, day_auto = compute_day_task_segments(records)
        all_task_entries.extend(day_entries)
        day_four_bills.append(compute_day_four_category_bill(records, task_entries=day_entries))
        for k in agg_auto_stats:
            agg_auto_stats[k] += day_auto[k]

        for entry in day_entries:
            distributed = _distribute_seconds_across_hours(
                entry.get("ts"),
                entry.get("seconds", 0),
                entry.get("hour"),
            )
            for h, sec in distributed.items():
                hour_focus_seconds[h] += sec

        # App seconds & single-screen app switches without double-counting mid-cycle snapshots
        day_app_closing: Dict[str, int] = collections.Counter()
        day_app_mid: Dict[str, int] = {}
        day_pairs_closing: Dict[str, int] = collections.Counter()
        day_pairs_mid: Dict[str, int] = {}
        day_app_sw_closing = 0
        day_app_sw_mid = 0
        day_app_sw_mid_dt: Optional[datetime.datetime] = None
        day_app_sw_mid_elapsed = 0
        day_app_sw_mid_hour: Optional[int] = None

        for r in records:
            ev = r.get("event", "")
            payload = r.get("payload") or {}
            dt = parse_iso_to_local(r.get("ts"))
            hour = dt.hour if dt is not None else None
            elapsed = max(0, _safe_int(payload.get("work_elapsed_s"), 0))
            app_map = _parse_app_seconds(payload.get("app_seconds"))
            app_sw = max(0, _safe_int(payload.get("app_switches"), 0))
            pairs_map = memory_integrations.parse_app_switch_pairs(payload.get("app_switch_pairs"))

            if ev in CYCLE_CLOSING_EVENTS:
                for k, v in app_map.items():
                    day_app_closing[k] += v
                for k, v in pairs_map.items():
                    day_pairs_closing[k] += v
                if app_sw > 0:
                    day_app_sw_closing += app_sw
                    dist = _distribute_seconds_across_hours(dt, max(60, elapsed), hour)
                    dist_total = sum(dist.values())
                    if dist_total > 0:
                        for h, sec in dist.items():
                            hour_app_switches[h] += app_sw * (sec / dist_total)
                    elif hour is not None:
                        hour_app_switches[hour] += app_sw
                day_app_mid = {}
                day_pairs_mid = {}
                day_app_sw_mid = 0
                day_app_sw_mid_dt = None
                day_app_sw_mid_elapsed = 0
                day_app_sw_mid_hour = None
            else:
                if app_map:
                    day_app_mid = app_map
                if pairs_map:
                    day_pairs_mid = pairs_map
                if app_sw > day_app_sw_mid:
                    day_app_sw_mid = app_sw
                    day_app_sw_mid_dt = dt
                    day_app_sw_mid_elapsed = elapsed
                    day_app_sw_mid_hour = hour

            if ev == "break_started" and elapsed >= FULL_FOCUS_THRESHOLD_SECONDS:
                total_full_cycles += 1
                if hour is not None:
                    hour_full_cycles[hour] += 1

            if ev in SWITCH_EVENTS and hour is not None:
                hour_switches[hour] += 1
                total_cross_screen_switches += 1
                if ev == "quick_switch_cancelled":
                    src = _normalize_interrupt_source(ev, payload)
                    interrupt_source_counts[src] += 1
                    interrupt_source_hours[src][hour] += 1

            if ev in ("paused_meeting", "paused_away", "break_escape", "pre_break_snooze"):
                weight = 2.0 if ev in ("paused_meeting", "break_escape") else 1.0
                src = _normalize_interrupt_source(ev, payload)
                interrupt_source_counts[src] += 1
                if hour is not None:
                    hour_interrupt_weight[hour] += weight
                    hour_interrupt_raw[hour] += 1
                    interrupt_source_hours[src][hour] += 1
                if ev == "pre_break_snooze" and hour is not None:
                    hour_sedentary_score[hour] += 2
                elif ev == "break_escape" and hour is not None:
                    hour_sedentary_score[hour] += 1

            if ev == "posture_alert":
                issue = (payload.get("issue") or "unknown").strip() or "unknown"
                posture_issue_counts[issue] += 1
                if hour is not None:
                    hour_posture_alerts[hour] += 1
                    hour_sedentary_score[hour] += 3

        for k, v in day_app_closing.items():
            total_app_seconds[k] += v
        for k, v in day_app_mid.items():
            total_app_seconds[k] += v
        for k, v in day_pairs_closing.items():
            total_app_switch_pairs[k] += v
        for k, v in day_pairs_mid.items():
            total_app_switch_pairs[k] += v
        if day_app_sw_mid > 0:
            dist = _distribute_seconds_across_hours(
                day_app_sw_mid_dt,
                max(60, day_app_sw_mid_elapsed),
                day_app_sw_mid_hour,
            )
            dist_total = sum(dist.values())
            if dist_total > 0:
                for h, sec in dist.items():
                    hour_app_switches[h] += day_app_sw_mid * (sec / dist_total)
            elif day_app_sw_mid_hour is not None:
                hour_app_switches[day_app_sw_mid_hour] += day_app_sw_mid
        total_single_screen_app_switches += day_app_sw_closing + day_app_sw_mid

    days_count = len(analyzed_dates)
    total_focus_minutes = round(sum(e["seconds"] for e in all_task_entries) / 60.0, 1)

    # 1) Best deep-focus hours
    hourly_focus_profile = []
    for h in range(24):
        f_min = round(hour_focus_seconds.get(h, 0.0) / 60.0, 1)
        cycles = hour_full_cycles.get(h, 0)
        intr = hour_interrupt_raw.get(h, 0)
        sw = hour_switches.get(h, 0)
        app_sw = int(round(hour_app_switches.get(h, 0.0)))
        if f_min >= 1.0 or cycles > 0:
            score = round(f_min + cycles * 25.0 - hour_interrupt_weight.get(h, 0.0) * 3.0, 1)
            hourly_focus_profile.append({
                "hour": h,
                "label": format_hour_slot(h),
                "focus_minutes": f_min,
                "full_cycles": cycles,
                "interrupts": intr,
                "switches": sw,
                "app_switches": app_sw,
                "score": score,
            })
    hourly_focus_profile.sort(key=lambda x: (-x["score"], -x["focus_minutes"], x["hour"]))
    best_focus_hours = sorted(x["hour"] for x in hourly_focus_profile[:3])

    # 2) High-frequency interruption sources & peak hours
    interrupt_hour_scores = []
    for h in range(24):
        iw = hour_interrupt_weight.get(h, 0.0)
        sw = hour_switches.get(h, 0)
        app_sw = int(round(hour_app_switches.get(h, 0.0)))
        if iw > 0 or sw >= 3 or app_sw >= 20:
            sc = round(iw * 3.0 + sw * 0.5 + (app_sw * 0.1 if app_sw >= 20 else 0.0), 1)
            interrupt_hour_scores.append((sc, hour_interrupt_raw.get(h, 0), sw + app_sw, h))
    interrupt_hour_scores.sort(key=lambda t: (-t[0], -t[1], -t[2], t[3]))
    high_interrupt_hours = [t[3] for t in interrupt_hour_scores[:3]]
    target_high_interrupt_hours = sorted(high_interrupt_hours)

    top_interrupt_sources = []
    for src, cnt in interrupt_source_counts.most_common(6):
        if src == "切窗犹豫取消" and cnt < 3:
            continue
        peak_hrs = sorted(h for h, _ in interrupt_source_hours[src].most_common(3))
        top_interrupt_sources.append({
            "source": src,
            "count": cnt,
            "peak_hours": peak_hrs,
        })
    top_interrupt_sources = top_interrupt_sources[:5]

    baseline_hourly_switches = {
        str(h): round(hour_switches.get(h, 0) / max(1, days_count), 2)
        for h in target_high_interrupt_hours
    }
    baseline_hourly_app_switches = {
        str(h): round(hour_app_switches.get(h, 0.0) / max(1, days_count), 2)
        for h in target_high_interrupt_hours
    }
    top_app_switch_pairs = [
        [pair, cnt]
        for pair, cnt in total_app_switch_pairs.most_common(5)
        if cnt > 0
    ]

    # 3) Posture / sedentary risk hours
    posture_candidates = []
    for h in range(24):
        pa = hour_posture_alerts.get(h, 0)
        sed = hour_sedentary_score.get(h, 0)
        if pa > 0 or sed > 0:
            posture_candidates.append((pa, sed, h))
    posture_candidates.sort(key=lambda t: (-t[0], -t[1], t[2]))
    posture_risk_hours = sorted(t[2] for t in posture_candidates[:3])

    # 4) Real project time bill (canonical Memory Hub tasks prioritized) & four-category time bill
    project_time_bill = aggregate_task_time_bill(all_task_entries, limit=12, task_index=task_index)
    four_category_time_bill = aggregate_four_category_time_bill(day_four_bills)

    top_app_minutes = [
        [name, round(secs / 60.0, 1)]
        for name, secs in total_app_seconds.most_common(8)
        if secs > 0
    ]
    im_app_minutes = [
        [name, round(secs / 60.0, 1)]
        for name, secs in total_app_seconds.most_common(12)
        if secs > 0 and any(kw in name.lower() for kw in IM_APP_KEYWORDS)
    ][:4]

    total_seg = agg_auto_stats["total_segments"]
    coverage_pct = round(agg_auto_stats["non_default_segments"] * 100.0 / total_seg, 1) if total_seg > 0 else 0.0
    override_pct = round(agg_auto_stats["manual_overrides"] * 100.0 / total_seg, 1) if total_seg > 0 else 0.0
    canonical_pct = round(agg_auto_stats["canonical_matched_segments"] * 100.0 / total_seg, 1) if total_seg > 0 else 0.0
    auto_tag_stats = {
        **agg_auto_stats,
        "coverage_pct": coverage_pct,
        "override_rate_pct": override_pct,
        "canonical_coverage_pct": canonical_pct,
    }

    return {
        "schema_version": 1,
        "window_days": window_days,
        "date_range": {"start": ref_start.isoformat(), "end": ref_end.isoformat()},
        "days_analyzed": days_count,
        "analyzed_dates": analyzed_dates,
        "total_events": total_events,
        "filtered_e2e_records": filtered_e2e_records,
        "total_focus_minutes": total_focus_minutes,
        "completed_full_focus_cycles": total_full_cycles,
        "single_screen_app_switches_total": total_single_screen_app_switches,
        "cross_screen_switches_total": total_cross_screen_switches,
        "top_app_switch_pairs": top_app_switch_pairs,
        "best_focus_hours": best_focus_hours,
        "hourly_focus_profile": hourly_focus_profile[:8],
        "high_interrupt_hours": high_interrupt_hours,
        "target_high_interrupt_hours": target_high_interrupt_hours,
        "top_interrupt_sources": top_interrupt_sources,
        "baseline_hourly_switches": baseline_hourly_switches,
        "baseline_hourly_app_switches": baseline_hourly_app_switches,
        "posture_risk_hours": posture_risk_hours,
        "posture_issue_counts": dict(posture_issue_counts),
        "four_category_time_bill": four_category_time_bill,
        "project_time_bill": project_time_bill,
        "top_app_minutes": top_app_minutes,
        "im_app_minutes": im_app_minutes,
        "auto_tag_stats": auto_tag_stats,
        "memory_hub_active_tasks_count": active_tasks_count,
    }


def read_keychain_api_key_interactive_only() -> str:
    if os.environ.get("XPC_SERVICE_NAME") or not sys.stdin.isatty():
        return ""
    try:
        res = subprocess.run(
            ["security", "find-generic-password", "-s", "com.freewindow.next", "-a", "openai_api_key", "-w"],
            capture_output=True,
            text=True,
            timeout=2,
        )
        if res.returncode == 0:
            return (res.stdout or "").strip()
    except Exception:
        pass
    return ""


def resolve_api_key(cfg: dict) -> str:
    return (
        (cfg.get("openAIApiKey") or "").strip()
        or (os.environ.get("OPENAI_API_KEY") or "").strip()
        or read_keychain_api_key_interactive_only()
    )


def requires_no_think_reasoning_effort(model: str) -> bool:
    normalized = (model or "").strip().lower()
    if not normalized:
        return False
    return any(seg.startswith(("hy4", "hunyuan")) for seg in normalized.split("#") if seg)


def build_rhythm_ai_payload(stats: dict, model: str) -> dict:
    compact_input = {
        "window_days": stats["window_days"],
        "days_analyzed": stats["days_analyzed"],
        "total_focus_minutes": stats["total_focus_minutes"],
        "completed_full_focus_cycles": stats["completed_full_focus_cycles"],
        "single_screen_app_switches_total": stats.get("single_screen_app_switches_total", 0),
        "cross_screen_switches_total": stats.get("cross_screen_switches_total", 0),
        "top_app_switch_pairs": stats.get("top_app_switch_pairs", [])[:4],
        "best_focus_hours": [format_hour_slot(h) for h in stats["best_focus_hours"]],
        "target_high_interrupt_hours": [format_hour_slot(h) for h in stats["target_high_interrupt_hours"]],
        "top_interrupt_sources": stats["top_interrupt_sources"][:4],
        "posture_risk_hours": [format_hour_slot(h) for h in stats["posture_risk_hours"]],
        "posture_issue_counts": stats["posture_issue_counts"],
        "four_category_time_bill": stats.get("four_category_time_bill"),
        "project_time_bill": stats["project_time_bill"][:6],
        "top_app_minutes": stats["top_app_minutes"][:6],
    }
    payload = {
        "model": model,
        "temperature": 0.3,
        "max_tokens": RHYTHM_AI_MAX_TOKENS,
        "messages": [
            {
                "role": "system",
                "content": (
                    "你是 FreeWindowNext 跨天个人节律记忆分析师。根据近 7–30 天脱敏统计，严格只输出合法 JSON 对象（不要 Markdown 代码块、不要多余说明），包含以下 3 个字段：\n"
                    '1. "morning_tip": 给次日首次开工桌宠展示的一句极简中文策略（18-45字，直接点出具体时段与动作，如保护深度专注时段、高打断时段静音或留意低头，不要寒暄）；\n'
                    '2. "rhythm_insights": 包含 3 条简明中文洞察的字符串数组，必须引用输入里的具体时段、打断源或项目时间占比；\n'
                    '3. "next_day_strategy": 一段不超过90字的次日可执行专注与健康安排。'
                ),
            },
            {
                "role": "user",
                "content": json.dumps(compact_input, ensure_ascii=False),
            },
        ],
    }
    if requires_no_think_reasoning_effort(model):
        payload["reasoning_effort"] = "no_think"
    return payload


def build_local_rhythm_insights(stats: dict) -> dict:
    best_hours = stats.get("best_focus_hours") or []
    interrupt_hours = stats.get("target_high_interrupt_hours") or []
    posture_hours = stats.get("posture_risk_hours") or []
    top_sources = stats.get("top_interrupt_sources") or []
    bill = stats.get("project_time_bill") or []

    parts = []
    if best_hours:
        parts.append(f"{best_hours[0]:02d}-{(best_hours[-1] + 1) % 24:02d}点优先排核心深度任务")
    if interrupt_hours:
        parts.append(f"{interrupt_hours[0]:02d}点前后高频打断，提前收起IM减少切屏")
    elif posture_hours:
        parts.append(f"{posture_hours[0]:02d}点前后易低头久坐，留意抬头伸展")
    if not parts:
        morning_tip = "今日开工先锁定单个核心任务，连续推进一个完整45分钟专注段。"
    else:
        morning_tip = "，".join(parts[:2]) + "。"

    insights = []
    if best_hours:
        insights.append(
            f"最佳深度专注时段集中在 {format_hour_list(best_hours)}，累计有效专注 {stats.get('total_focus_minutes', 0)} 分钟（完整 45m 周期 {stats.get('completed_full_focus_cycles', 0)} 次）。"
        )
    else:
        insights.append(
            f"近 {stats.get('days_analyzed', 0)} 天有效专注样本较少（{stats.get('total_focus_minutes', 0)} 分钟），继续积累跨天数据以刻画黄金专注窗口。"
        )

    if top_sources:
        s0 = top_sources[0]
        peak_txt = format_hour_list(s0.get("peak_hours") or interrupt_hours)
        insights.append(f"头号打断源为「{s0['source']}」（{s0['count']} 次），主要集中在 {peak_txt}。")
    else:
        insights.append("近期未检测到显著集中的中断高峰，切屏与会议节奏总体平稳。")

    if bill:
        b0 = bill[0]
        posture_note = f"；易低头/久坐时段在 {format_hour_list(posture_hours)}" if posture_hours else ""
        insights.append(f"项目时间账单首位为「{b0['tag']}」（{b0['minutes']} 分钟，占 {b0['share_pct']}%）{posture_note}。")
    elif posture_hours:
        insights.append(f"坐姿/久坐提醒主要发生在 {format_hour_list(posture_hours)}，建议到点起身活动肩颈。")
    else:
        insights.append("坐姿提醒记录较少，保持每 45 分钟自然休息远眺的节奏即可。")

    strategy_bits = []
    if best_hours:
        strategy_bits.append(f"把最重要的开发/撰写任务放在 {format_hour_slot(best_hours[0])}")
    if interrupt_hours:
        strategy_bits.append(f"{format_hour_slot(interrupt_hours[0])} 集中处理沟通并减少临时切窗")
    if posture_hours:
        strategy_bits.append(f"{format_hour_slot(posture_hours[0])} 注意屏幕距离与肩颈放松")
    next_day_strategy = "；".join(strategy_bits) + "。" if strategy_bits else "延续 45 分钟专注与 5 分钟强制休息节律，逐步沉淀项目时间账单。"

    return {
        "morning_tip": morning_tip,
        "rhythm_insights": insights,
        "next_day_strategy": next_day_strategy,
    }


def parse_rhythm_ai_json(raw_text: str) -> Optional[dict]:
    if not raw_text or not isinstance(raw_text, str):
        return None
    text = raw_text.strip()
    fence = re.search(r"```(?:json)?\s*(\{.*?\})\s*```", text, flags=re.S | re.I)
    if fence:
        text = fence.group(1).strip()
    else:
        first_brace = text.find("{")
        last_brace = text.rfind("}")
        if first_brace != -1 and last_brace > first_brace:
            text = text[first_brace : last_brace + 1]

    try:
        parsed = json.loads(text)
    except Exception:
        return None
    if not isinstance(parsed, dict):
        return None

    tip = str(parsed.get("morning_tip") or "").strip().strip("「」\"'“”")
    insights_raw = parsed.get("rhythm_insights")
    insights = [
        str(x).strip()
        for x in (insights_raw if isinstance(insights_raw, list) else [])
        if str(x).strip()
    ][:4]
    strategy = str(parsed.get("next_day_strategy") or "").strip()

    if not tip or len(tip) < 6:
        return None
    if len(tip) > 68:
        tip = tip[:68].rstrip("，、;； ") + "。"
    return {
        "morning_tip": tip,
        "rhythm_insights": insights,
        "next_day_strategy": strategy,
    }


def synthesize_rhythm_insights(stats: dict, cfg: dict, no_ai: bool = False) -> Tuple[dict, dict]:
    fallback = build_local_rhythm_insights(stats)
    model = (cfg.get("openAIModel") or "hy4").strip() or "hy4"
    started = time.monotonic()

    if no_ai:
        return fallback, {
            "used_ai": False,
            "latency_ms": 0,
            "http_status": None,
            "error_kind": "disabled_by_flag",
            "model": model,
        }

    api_key = resolve_api_key(cfg)
    if not api_key:
        return fallback, {
            "used_ai": False,
            "latency_ms": int((time.monotonic() - started) * 1000),
            "http_status": None,
            "error_kind": "no_api_key",
            "model": model,
        }

    base = (cfg.get("openAIBaseURL") or "https://api.openai.com/v1").rstrip("/")
    payload = build_rhythm_ai_payload(stats, model)
    req = urllib.request.Request(
        f"{base}/chat/completions",
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {api_key}"},
        method="POST",
    )
    # Direct opener bypassing http_proxy/https_proxy env vars (safe for intranet TokenLink & launchd)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(req, timeout=RHYTHM_AI_TIMEOUT_SECONDS) as resp:
            status = getattr(resp, "status", 200)
            data = json.loads(resp.read().decode("utf-8"))
            first_choice = data["choices"][0]
            finish_reason = first_choice.get("finish_reason")
            content = (first_choice["message"].get("content") or "").strip()
            ms = int((time.monotonic() - started) * 1000)
            parsed = parse_rhythm_ai_json(content)
            if not parsed:
                return fallback, {
                    "used_ai": False,
                    "latency_ms": ms,
                    "http_status": status,
                    "finish_reason": finish_reason,
                    "error_kind": "parse_error",
                    "model": model,
                }
            merged = {
                "morning_tip": parsed["morning_tip"],
                "rhythm_insights": parsed["rhythm_insights"] or fallback["rhythm_insights"],
                "next_day_strategy": parsed["next_day_strategy"] or fallback["next_day_strategy"],
            }
            return merged, {
                "used_ai": True,
                "latency_ms": ms,
                "http_status": status,
                "finish_reason": finish_reason,
                "error_kind": None,
                "model": model,
            }
    except urllib.error.HTTPError as e:
        ms = int((time.monotonic() - started) * 1000)
        kind = "http_auth" if e.code in (401, 403) else ("http_rate_limit" if e.code == 429 else f"http_{e.code}")
        return fallback, {"used_ai": False, "latency_ms": ms, "http_status": e.code, "error_kind": kind, "model": model}
    except (TimeoutError, socket.timeout):
        ms = int((time.monotonic() - started) * 1000)
        return fallback, {"used_ai": False, "latency_ms": ms, "http_status": None, "error_kind": "timeout", "model": model}
    except urllib.error.URLError as e:
        ms = int((time.monotonic() - started) * 1000)
        kind = "timeout" if isinstance(e.reason, (TimeoutError, socket.timeout)) else "network_error"
        return fallback, {"used_ai": False, "latency_ms": ms, "http_status": None, "error_kind": kind, "model": model}
    except Exception:
        ms = int((time.monotonic() - started) * 1000)
        return fallback, {"used_ai": False, "latency_ms": ms, "http_status": None, "error_kind": "parse_or_unknown_error", "model": model}


def render_rhythm_markdown(memory: dict) -> str:
    dr = memory.get("date_range") or {}
    lines = [
        f"# FreeWindowNext 个人节律记忆（近 {memory.get('window_days', 14)} 天）",
        "",
        f"- **更新时间**：`{memory.get('generated_at', '')}`",
        f"- **统计窗口**：`{dr.get('start', '')}` ~ `{dr.get('end', '')}`（有效日志 {memory.get('days_analyzed', 0)} 天，共 {memory.get('total_events', 0)} 条事件）",
        f"- **累计有效专注**：{memory.get('total_focus_minutes', 0)} 分钟（完整 45 分钟专注 {memory.get('completed_full_focus_cycles', 0)} 次）",
        f"- **累计切换概况**：单屏 App 切换 {memory.get('single_screen_app_switches_total', 0)} 次，跨屏热键切窗 {memory.get('cross_screen_switches_total', 0)} 次",
        f"- **生成模式**：{'AI（' + str((memory.get('ai_meta') or {}).get('model', '')) + '）' if memory.get('used_ai') else '本地规则降级'}",
        "",
        "## 次日桌宠早间一句策略",
        f"> {memory.get('morning_tip', '')}",
        "",
        f"- **行为验收目标高打断小时**：`{memory.get('target_high_interrupt_hours', [])}`（基线日均跨屏热键：`{json.dumps(memory.get('baseline_hourly_switches', {}), ensure_ascii=False)}`，基线日均单屏切换：`{json.dumps(memory.get('baseline_hourly_app_switches', {}), ensure_ascii=False)}`）",
        "",
        "## 1. 最佳深度专注时段",
        f"- **推荐黄金时段**：{format_hour_list(memory.get('best_focus_hours') or [])}",
    ]
    for item in (memory.get("hourly_focus_profile") or [])[:5]:
        lines.append(
            f"  - `{item['label']}`：有效专注 {item['focus_minutes']}m，完整周期 {item['full_cycles']} 次，打断 {item['interrupts']} 次，单屏切换 {item.get('app_switches', 0)} 次，跨屏热键 {item['switches']} 次"
        )
    if memory.get("top_app_switch_pairs"):
        pairs_str = "、".join(f"{p}({c})" for p, c in memory["top_app_switch_pairs"][:5])
        lines.append(f"- **高频单屏切换路径**：{pairs_str}")

    lines.extend([
        "",
        "## 2. 高频打断源与高打断时段",
        f"- **高打断时段**：{format_hour_list(memory.get('target_high_interrupt_hours') or [])}",
    ])
    sources = memory.get("top_interrupt_sources") or []
    if sources:
        for s in sources:
            lines.append(f"  - **{s['source']}**：{s['count']} 次（高峰：{format_hour_list(s.get('peak_hours') or [])}）")
    else:
        lines.append("  - 暂无显著高频打断源")

    lines.extend([
        "",
        "## 3. 易低头 / 久坐风险时段",
        f"- **高风险时段**：{format_hour_list(memory.get('posture_risk_hours') or [])}",
        f"- **坐姿告警分布**：`{json.dumps(memory.get('posture_issue_counts') or {}, ensure_ascii=False)}`",
        "",
        "## 4. 四分类时间账单（深度专注 / 沟通协作 / 会议 / 休息）",
    ])
    lines.extend(render_four_category_markdown_lines(memory.get("four_category_time_bill")))

    lines.extend([
        "",
        "## 5. 按自动任务标签归类的真实项目时间账单（深度专注拆解）",
    ])
    bill = memory.get("project_time_bill") or []
    if bill:
        lines.append("| 任务标签 | 专注时长（分钟） | 专注段数 | 占比 |")
        lines.append("|---|---:|---:|---:|")
        for row in bill:
            label = row["tag"]
            if row.get("canonical_project"):
                label = f"{label}（{row['canonical_project']}）"
            lines.append(f"| {label} | {row['minutes']} | {row['sessions']} | {row['share_pct']}% |")
    else:
        lines.append("- 暂无可归类专注时长记录")

    auto_stats = memory.get("auto_tag_stats") or {}
    lines.extend([
        f"- 自动打标覆盖率：{auto_stats.get('coverage_pct', 0)}%（非默认标签 {auto_stats.get('non_default_segments', 0)}/{auto_stats.get('total_segments', 0)} 段，权威任务对齐 {auto_stats.get('canonical_coverage_pct', 0)}%，人工覆写率 {auto_stats.get('override_rate_pct', 0)}%）",
        "",
        "## 6. 跨天节律洞察与次日安排",
    ])
    for ins in memory.get("rhythm_insights") or []:
        lines.append(f"- {ins}")
    if memory.get("next_day_strategy"):
        lines.append(f"- **次日安排**：{memory['next_day_strategy']}")

    return "\n".join(lines) + "\n"


def refresh_rhythm_memory(
    days: int = 14,
    end_date: Optional[datetime.date] = None,
    logs_dir: pathlib.Path = LOGS_DIR,
    config_file: pathlib.Path = CONFIG_FILE,
    output_json: pathlib.Path = MEMORY_JSON_FILE,
    output_md: pathlib.Path = MEMORY_MD_FILE,
    dry_run: bool = False,
    no_ai: bool = False,
    cfg: Optional[dict] = None,
    memory_hub_tasks_file: Optional[pathlib.Path] = None,
) -> dict:
    now_local = datetime.datetime.now().astimezone()
    effective_cfg = cfg if cfg is not None else load_config(config_file)
    stats = aggregate_rhythm_window(
        logs_dir=logs_dir,
        days=days,
        end_date=end_date,
        memory_hub_tasks_file=memory_hub_tasks_file,
    )
    synthesized, ai_meta = synthesize_rhythm_insights(stats, effective_cfg, no_ai=no_ai)

    memory = {
        **stats,
        "generated_at": now_local.isoformat(timespec="seconds"),
        "morning_tip": synthesized["morning_tip"],
        "rhythm_insights": synthesized["rhythm_insights"],
        "next_day_strategy": synthesized["next_day_strategy"],
        "used_ai": bool(ai_meta.get("used_ai")),
        "ai_meta": ai_meta,
    }
    md_content = render_rhythm_markdown(memory)

    if not dry_run:
        secure_write(output_json, json.dumps(memory, indent=2, ensure_ascii=False) + "\n")
        secure_write(output_md, md_content)
        telemetry_payload = {
            "used_ai": str(bool(ai_meta.get("used_ai"))).lower(),
            "latency_ms": str(ai_meta.get("latency_ms", 0)),
            "model": str(ai_meta.get("model", "")),
            "caller": "rhythm_memory",
            "window_days": str(memory["window_days"]),
            "days_analyzed": str(memory["days_analyzed"]),
        }
        if ai_meta.get("http_status") is not None:
            telemetry_payload["http_status"] = str(ai_meta["http_status"])
        if ai_meta.get("finish_reason"):
            telemetry_payload["finish_reason"] = str(ai_meta["finish_reason"])
        if ai_meta.get("error_kind"):
            telemetry_payload["error_kind"] = str(ai_meta["error_kind"])
        append_jsonl_event("openai_advice_result", telemetry_payload, logs_dir=logs_dir, now=now_local)

    return {
        "status": "ok",
        "dry_run": dry_run,
        "output_json": str(output_json),
        "output_md": str(output_md),
        "memory": memory,
        "markdown": md_content if dry_run else None,
    }


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="FreeWindowNext cross-day personal rhythm memory builder")
    parser.add_argument("--days", type=int, default=14, help="Lookback window in days (recommended 7-30, default 14)")
    parser.add_argument("--end-date", help="End date YYYY-MM-DD (default: today local)")
    parser.add_argument("--dry-run", action="store_true", help="Compute and print JSON without writing files or telemetry")
    parser.add_argument("--no-ai", action="store_true", help="Skip LLM call and use local rule synthesis only")
    parser.add_argument("--logs-dir", type=pathlib.Path, default=LOGS_DIR)
    parser.add_argument("--config-file", type=pathlib.Path, default=CONFIG_FILE)
    parser.add_argument("--output-json", type=pathlib.Path, default=MEMORY_JSON_FILE)
    parser.add_argument("--output-md", type=pathlib.Path, default=MEMORY_MD_FILE)
    args = parser.parse_args(argv)

    end_d = datetime.date.fromisoformat(args.end_date) if args.end_date else None
    result = refresh_rhythm_memory(
        days=args.days,
        end_date=end_d,
        logs_dir=args.logs_dir,
        config_file=args.config_file,
        output_json=args.output_json,
        output_md=args.output_md,
        dry_run=args.dry_run,
        no_ai=args.no_ai,
    )
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
