#!/usr/bin/env python
"""
Helpers to interact with OpenShift CI Prow/Gangway.

This module provides a CLI and library interface for:
- Triggering Prow jobs via Gangway API
- Waiting for job completion
- Downloading job artifacts
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from enum import StrEnum
from pathlib import Path
from typing import Any, Literal, Mapping, NoReturn, TypedDict

import requests
import yaml  # type: ignore


class JobStatus(TypedDict, total=False):
    """ProwJob status fields."""

    state: str
    url: str
    startTime: str
    completionTime: str
    pendingTime: str


class JobMetadata(TypedDict, total=False):
    """ProwJob metadata fields."""

    name: str
    namespace: str
    uid: str


class ProwJob(TypedDict, total=False):
    """ProwJob structure returned by Prow API."""

    apiVersion: str
    kind: str
    metadata: JobMetadata
    status: JobStatus
    spec: dict[str, Any]


__all__ = [
    # Exceptions
    "AppError",
    # Enums and Types
    "JobState",
    "JobStatus",
    "JobMetadata",
    "ProwJob",
    # Job operations
    "trigger_job",
    "wait_job_completion",
    "wait_job_for_state",
    "process_job_results",
    # Artifact operations
    "download_job_artifacts",
    "download_job_artifacts_patterns",
    "download_job_artifact_dirs",
    "fetch_job_artifact",
    # Job retrieval
    "get_job_from_id",
    "get_job_from_url",
    # Authentication
    "get_gangway_token",
]


class JobState(StrEnum):
    """Prow job states."""

    PENDING = "pending"
    TRIGGERED = "triggered"
    SUCCESS = "success"
    FAILURE = "failure"
    ABORTED = "aborted"
    ERROR = "error"


COMPLETED_STATES: tuple[str, ...] = (
    JobState.SUCCESS.value,
    JobState.FAILURE.value,
    JobState.ABORTED.value,
    JobState.ERROR.value,
)

# Default URLs - can be overridden via environment variables for testing
# or connecting to different OpenShift CI environments
PROW_URL = os.getenv("PROW_URL", "https://prow.ci.openshift.org")
PROW_GCS_WEB_URL = os.getenv(
    "PROW_GCS_WEB_URL",
    "https://gcsweb-ci.apps.master.ci.devcluster.openshift.com/gcs",
)
GANGWAY_API_URL = os.getenv(
    "GANGWAY_API_URL",
    "https://gangway-ci.apps.master.ci.devcluster.openshift.com/v1",
)
GANGWAY_SECRET_NAME = os.getenv("GANGWAY_SECRET_NAME", "OpenShift CI Gangway")
_gangway_token_cache: str | None = None


class AppError(RuntimeError):
    def __init__(
        self, message: str, *, exit_code: int = 1, print_to_stderr: bool = True
    ) -> None:
        super().__init__(message)
        self.exit_code = exit_code
        self.print_to_stderr = print_to_stderr


def _format_http_error(
    *,
    action: str,
    url: str,
    status_code: int | None = None,
    reason: str | None = None,
) -> str:
    bits: list[str] = [f"{action} failed."]
    if status_code is not None:
        reason_part = f" ({reason})" if reason else ""
        bits.append(f"HTTP {status_code}{reason_part}.")
    bits.append(f"URL: <{url}>")
    return " ".join(bits)


def _raise_for_http_error(
    err: requests.exceptions.HTTPError,
    *,
    action: str,
    url: str,
    hints: dict[int, str] | None = None,
) -> NoReturn:
    """
    Convert an HTTPError to an AppError with consistent formatting.

    Args:
        err: The HTTPError exception.
        action: Description of what was being attempted.
        url: The URL that was accessed.
        hints: Optional mapping of status codes to additional hint messages.
    """
    resp = err.response
    status = getattr(resp, "status_code", None)
    reason = getattr(resp, "reason", None)

    base_msg = _format_http_error(
        action=action, url=url, status_code=status, reason=reason
    )

    # Check for specific status hints
    if hints and status in hints:
        raise AppError(f"{base_msg} {hints[status]}", exit_code=2) from None

    raise AppError(base_msg, exit_code=2) from None


def _raise_for_network_error(
    err: requests.exceptions.RequestException,
    *,
    action: str,
    url: str,
) -> NoReturn:
    """Convert a network error to an AppError with consistent formatting."""
    raise AppError(
        f"{action} failed due to a network error: {err}. URL: <{url}>",
        exit_code=2,
    ) from None


def _job_url(job: Mapping[str, Any]) -> str | None:
    url = job.get("status", {}).get("url")
    return str(url) if url else None


def _job_gs_prefix(job: Mapping[str, Any]) -> str | None:
    """
    Returns the 'bucket/path' portion used by gs://... derived from the job URL, if available.
    Example:
        https://prow.ci.openshift.org/view/gs/<bucket>/<path...> -> <bucket>/<path...>
    """
    url = _job_url(job)
    if not url:
        return None
    marker = "/view/gs/"
    if marker not in url:
        return None
    return url.split(marker, 1)[1].strip("/")


def _prowjob_yaml_url(job_id: str) -> str:
    cleaned = (job_id or "").strip()
    return f"{PROW_URL}/prowjob?prowjob={cleaned}"


def _print_job_details(*, job_id: str, job: Mapping[str, Any] | None) -> None:
    print(f"[INFO] ProwJob ID: <{job_id}>")
    print(f"[INFO] ProwJob YAML URL: <{_prowjob_yaml_url(job_id)}>")
    if not job:
        print("[WARN] ProwJob details are not available yet (could not fetch payload).")
        print("[INFO] ProwJob status.url: <unset>")
        return
    status_url = _job_url(job)
    state = str(job.get("status", {}).get("state", ""))
    print(f"[INFO] ProwJob status.state: <{state or 'unknown'}>")
    print(f"[INFO] ProwJob status.url: <{status_url or 'unset'}>")


def _try_get_job_from_id(
    job_id: str,
    *,
    session: requests.Session,
    attempts: int = 5,
    sleep_seconds: float = 2.0,
) -> dict[str, Any] | None:
    last_err: AppError | None = None
    for i in range(max(1, attempts)):
        try:
            return get_job_from_id(job_id, session=session)
        except AppError as err:
            last_err = err
            if i < attempts - 1:
                time.sleep(sleep_seconds)
            continue
    if last_err:
        print(
            f"[WARN] Unable to fetch ProwJob <{job_id}> yet: {last_err}",
            file=sys.stderr,
        )
    return None


def _safe_join_outdir(*, outdir: Path, rel_path: str) -> Path:
    p = Path((rel_path or "").strip())
    if str(p).strip() == "":
        raise AppError("Artifact path is empty.", exit_code=2)
    if p.is_absolute() or ".." in p.parts:
        raise AppError(
            f"Artifact path <{rel_path}> is invalid (must be a relative path without '..').",
            exit_code=2,
        )
    return outdir / p


def _classify_gcs_artifact_path(
    *,
    gs_prefix: str,
    rel_path: str,
) -> Literal["file", "dir", "missing", "unknown"]:
    cleaned = (rel_path or "").strip().lstrip("/")
    if cleaned == "":
        return "unknown"
    if cleaned.endswith("/"):
        return "dir"

    src = f"gs://{gs_prefix}/{cleaned}"
    proc = subprocess.run(
        ["gsutil", "ls", src],
        check=False,
        capture_output=True,
        text=True,
    )
    combined = ((proc.stdout or "") + "\n" + (proc.stderr or "")).strip()
    if proc.returncode != 0:
        if "No URLs matched" in combined:
            return "missing"
        return "unknown"

    lines = [ln.strip() for ln in (proc.stdout or "").splitlines() if ln.strip()]
    if not lines:
        return "unknown"

    # If any listed entry is under <src>/ then <src> behaves like a directory prefix.
    if any(ln.startswith(src + "/") for ln in lines):
        return "dir"

    # Otherwise, if the object itself is listed, treat it as a file-like object.
    if any(ln.rstrip("/") == src for ln in lines):
        return "file"

    return "unknown"


def _looks_like_html_response(resp: requests.Response) -> bool:
    content_type = (resp.headers.get("Content-Type") or "").lower()
    if "text/html" in content_type:
        return True
    head = (resp.content or b"")[:1024].lstrip().lower()
    return head.startswith(b"<!doctype html") or head.startswith(b"<html")


def _looks_like_glob(pattern: str) -> bool:
    cleaned = (pattern or "").strip()
    if cleaned == "":
        return False
    # gsutil supports wildcard characters (*, ?, []) and users often use ** for recursion.
    return any(ch in cleaned for ch in ("*", "?", "[", "]")) or "**" in cleaned


def _list_gcs_matches(
    *,
    gs_prefix: str,
    pattern: str,
    is_recursive: bool,
) -> list[str]:
    cleaned = (pattern or "").strip().lstrip("/")
    if cleaned == "":
        raise AppError("Artifact pattern is empty.", exit_code=2)

    _ensure_gsutil_available()
    src = f"gs://{gs_prefix}/{cleaned}"
    if cleaned.endswith("/"):
        src = src + "**"
        is_recursive = True

    args = ["gsutil", "ls"]
    if is_recursive:
        args.append("-r")
    args.append(src)

    proc = subprocess.run(args, check=False, capture_output=True, text=True)
    combined = ((proc.stdout or "") + "\n" + (proc.stderr or "")).strip()
    if proc.returncode != 0:
        if "No URLs matched" in combined:
            return []
        raise AppError(
            f"Listing artifacts failed (gsutil exit {proc.returncode}). Source: <{src}>\n{combined}",
            exit_code=2,
        )

    matches: list[str] = []
    for ln in (proc.stdout or "").splitlines():
        s = ln.strip()
        if not s or s.startswith("TOTAL:"):
            continue
        if not s.startswith("gs://"):
            continue
        if s.endswith("/"):
            # Directory marker/prefix.
            continue
        matches.append(s)
    return matches


def download_job_artifacts_patterns(
    job: Mapping[str, Any],
    patterns: list[str],
    *,
    outdir: str | Path | None = None,
    session: requests.Session | None = None,
    recursive: bool = False,
) -> list[Path]:
    """
    Download artifacts from a job by relative path patterns.

    Supports:
    - Exact files (download via HTTPS when possible)
    - Directory prefixes (trailing '/'; downloaded recursively)
    - Glob patterns (handled via gsutil listing + downloads)
    """
    if not patterns:
        return []

    job_url = _job_url(job)
    if not job_url:
        raise AppError(
            "Cannot download artifacts because the job payload has no status.url.",
            exit_code=2,
        )

    outdir_path = Path(outdir) if outdir is not None else (Path.cwd() / "artifacts")
    outdir_path.mkdir(parents=True, exist_ok=True)

    sess = session or requests.Session()
    downloaded: list[Path] = []

    gs_prefix = _job_gs_prefix(job)
    gs_base = f"gs://{gs_prefix}/" if gs_prefix else None

    for raw in patterns:
        cleaned = (raw or "").strip()
        if cleaned == "":
            continue
        cleaned = cleaned.lstrip("/")

        is_dir_prefix = cleaned.endswith("/")
        has_glob = _looks_like_glob(cleaned)
        is_recursive = recursive or is_dir_prefix or ("**" in cleaned)

        # Exact file (fast path): use HTTPS, which avoids requiring gsutil.
        if not has_glob and not is_dir_prefix:
            output_path = fetch_job_artifact(
                job_url, cleaned, outdir_path, session=sess
            )
            print(
                f"[INFO] Downloaded artifact <{cleaned}> to <{output_path.as_posix()}>"
            )
            downloaded.append(output_path)
            continue

        if not gs_prefix:
            raise AppError(
                "Cannot resolve artifact glob/directory patterns because the job payload has no status.url with /view/gs/.",
                exit_code=2,
            )

        matches = _list_gcs_matches(
            gs_prefix=gs_prefix, pattern=cleaned, is_recursive=is_recursive
        )
        if not matches:
            hint = (
                "try adding a trailing '/' for a directory download"
                if not has_glob
                else "check the pattern"
            )
            raise AppError(
                f"No artifacts matched pattern <{cleaned}>. {hint}. Job: <{job_url}>",
                exit_code=2,
            )

        for obj in matches:
            if not gs_base or not obj.startswith(gs_base):
                # Best-effort fallback: place into outdir by basename.
                rel = Path(obj).name
            else:
                rel = obj[len(gs_base) :]

            local_dest = _safe_join_outdir(outdir=outdir_path, rel_path=rel)
            local_dest.parent.mkdir(parents=True, exist_ok=True)
            proc = subprocess.run(
                ["gsutil", "cp", obj, str(local_dest)],
                check=False,
                capture_output=True,
                text=True,
            )
            if proc.returncode != 0:
                combined = ((proc.stdout or "") + "\n" + (proc.stderr or "")).strip()
                raise AppError(
                    f"Downloading artifact failed (gsutil exit {proc.returncode}). Source: <{obj}>\n{combined}",
                    exit_code=2,
                )
            downloaded.append(local_dest)
            print(f"[INFO] Downloaded artifact <{rel}> to <{local_dest.as_posix()}>")

    return downloaded


def download_job_artifacts(
    job: Mapping[str, Any],
    artifact_paths: list[str],
    *,
    outdir: str | Path | None = None,
    session: requests.Session | None = None,
) -> list[Path]:
    """Download specific artifact files from a job by their relative paths."""
    return download_job_artifacts_patterns(
        job, artifact_paths, outdir=outdir, session=session, recursive=False
    )


def download_job_artifact_dirs(
    job: Mapping[str, Any],
    dir_paths: list[str],
    *,
    outdir: str | Path | None = None,
    session: requests.Session | None = None,
) -> None:
    """Download entire directories of artifacts from a job."""
    download_job_artifacts_patterns(
        job, dir_paths, outdir=outdir, session=session, recursive=True
    )


def get_truncated_hashed(token: str) -> str:
    hash_obj = hashlib.sha512(token.encode())
    hashed_token = hash_obj.hexdigest()
    return hashed_token[: len(hashed_token) // 2]


def get_gangway_token() -> str:
    global _gangway_token_cache
    if _gangway_token_cache is not None:
        return _gangway_token_cache

    token = os.getenv("GANGWAY_TOKEN")
    if not token:
        raise AppError(
            "GANGWAY_TOKEN is not set. Export it before using --trigger.",
            exit_code=2,
        )

    _gangway_token_cache = token
    return token


def fetch_job_artifact(
    job_url: str,
    artifact_path: str,
    outdir: str | Path | None = None,
    *,
    session: requests.Session | None = None,
    timeout_seconds: int = 60,
) -> Path:
    """
    Download an artifact (file) from a Prow job URL (prow view/gs or gcsweb).
    """
    if outdir is None:
        outdir = Path.cwd() / "artifacts"
    outdir = Path(outdir)
    outdir.mkdir(parents=True, exist_ok=True)

    job_artifacts_url = job_url.replace(f"{PROW_URL}/view/gs", PROW_GCS_WEB_URL)
    artifact_url = f"{job_artifacts_url.rstrip('/')}/{artifact_path.lstrip('/')}"
    if not artifact_path or artifact_path.strip() == "":
        raise AppError("Artifact path is empty.", exit_code=2, print_to_stderr=False)
    if artifact_path.strip().endswith("/"):
        raise AppError(
            f"Artifact path <{artifact_path}> looks like a directory. Use --download-artifact-dir (or pass a file path).",
            exit_code=2,
        )
    output_path = _safe_join_outdir(outdir=outdir, rel_path=artifact_path.lstrip("/"))
    output_path.parent.mkdir(parents=True, exist_ok=True)
    if output_path.exists() and output_path.is_dir():
        raise AppError(
            f"Cannot write artifact to <{output_path.as_posix()}> because it is a directory. "
            f"Path <{artifact_path}> may be a directory; try adding a trailing '/' or use --download-artifact-dir.",
            exit_code=2,
        )

    sess = session or requests.Session()
    try:
        resp = sess.get(artifact_url, timeout=timeout_seconds)
        resp.raise_for_status()
    except requests.exceptions.HTTPError as err:
        _raise_for_http_error(
            err,
            action="Downloading Prow job artifact",
            url=artifact_url,
            hints={404: "The job/artifact may have expired or the path is wrong."},
        )
    except requests.exceptions.RequestException as err:
        _raise_for_network_error(
            err, action="Downloading Prow job artifact", url=artifact_url
        )

    if _looks_like_html_response(resp):
        raise AppError(
            f"Refusing to save HTML response for artifact <{artifact_path}>. "
            f"This usually means the path is wrong or points at a directory listing. "
            f"URL: <{artifact_url}>",
            exit_code=2,
            print_to_stderr=False,
        )

    try:
        output_path.write_bytes(resp.content)
    except IsADirectoryError:
        raise AppError(
            f"Cannot write artifact to <{output_path.as_posix()}> because it is a directory. "
            f"Path <{artifact_path}> may be a directory; try adding a trailing '/' or use --download-artifact-dir.",
            exit_code=2,
        ) from None
    return output_path


def get_job_from_url(
    job_url: str,
    *,
    outdir: str | Path | None = None,
    session: requests.Session | None = None,
) -> dict[str, Any]:
    """
    Get the attributes of a Prow job from its URL (by downloading prowjob.json).
    """
    prowjob_path = fetch_job_artifact(job_url, "prowjob.json", outdir, session=session)
    job = json.loads(prowjob_path.read_text(encoding="utf-8"))
    print(
        f"[INFO] Matched Prow Job: <{job.get('metadata', {}).get('name', 'unknown')}>"
    )
    return job


def get_job_from_id(
    job_id: str, *, session: requests.Session | None = None, timeout_seconds: int = 60
) -> dict[str, Any]:
    """
    Get the attributes of a Prow job from its ID (via /prowjob?prowjob=<id>, YAML payload).
    """
    job_yaml_url = f"{PROW_URL}/prowjob"

    sess = session or requests.Session()
    full_url = f"{job_yaml_url}?prowjob={job_id}"
    try:
        resp = sess.get(
            job_yaml_url, params={"prowjob": job_id}, timeout=timeout_seconds
        )
        resp.raise_for_status()
        job_yaml = resp.text
    except requests.exceptions.HTTPError as err:
        _raise_for_http_error(
            err,
            action=f"Fetching ProwJob <{job_id}>",
            url=full_url,
            hints={
                404: "The ProwJob ID may be wrong, too old, or already garbage-collected.",
                401: "This looks like an authentication/authorization issue.",
                403: "This looks like an authentication/authorization issue.",
            },
        )
    except requests.exceptions.RequestException as err:
        _raise_for_network_error(
            err, action=f"Fetching ProwJob <{job_id}>", url=full_url
        )

    try:
        job = yaml.safe_load(job_yaml)
    except yaml.YAMLError as err:
        raise AppError(
            f"Fetched ProwJob <{job_id}>, but failed to parse YAML: {err}. "
            f"URL: <{job_yaml_url}?prowjob={job_id}>",
            exit_code=2,
        ) from None

    if not isinstance(job, dict):
        raise AppError(
            f"Fetched ProwJob <{job_id}>, but got unexpected payload type: {type(job)}",
            exit_code=2,
        )

    return job


def wait_job_for_state(
    job: Mapping[str, Any],
    expected_states: list[str],
    *,
    poll_seconds: int = 90,
    max_seconds: int | None = None,
    artifacts_dir: str | Path | None = None,
    session: requests.Session | None = None,
) -> dict[str, Any]:
    """
    Wait until a Prow job reaches one of the expected states.
    """
    if artifacts_dir is None:
        artifacts_dir = Path.cwd() / "artifacts"
    artifacts_dir = Path(artifacts_dir)
    artifacts_dir.mkdir(parents=True, exist_ok=True)

    job_id = str(job.get("metadata", {}).get("name", ""))
    job_state = str(job.get("status", {}).get("state", ""))

    start = time.monotonic()
    sess = session or requests.Session()
    last_refresh_warn: float | None = None

    while True:
        if max_seconds is not None and (time.monotonic() - start) > max_seconds:
            raise AppError(
                f"Timed out waiting for Prow Job <{job_id}> to reach one of {expected_states}; last state <{job_state}>.",
                exit_code=2,
            )

        try:
            refreshed = get_job_from_id(job_id, session=sess)
        except AppError as err:
            now = time.monotonic()
            if last_refresh_warn is None or (now - last_refresh_warn) > max(
                30, poll_seconds
            ):
                print(
                    f"[WARN] Failed to refresh Prow Job <{job_id}>: {err}",
                    file=sys.stderr,
                )
                last_refresh_warn = now
            refreshed = None
        except Exception as err:
            now = time.monotonic()
            if last_refresh_warn is None or (now - last_refresh_warn) > max(
                30, poll_seconds
            ):
                print(
                    f"[WARN] Failed to refresh Prow Job <{job_id}> due to an unexpected error: {err}",
                    file=sys.stderr,
                )
                last_refresh_warn = now
            refreshed = None

        if refreshed:
            job = refreshed
            job_id = str(job.get("metadata", {}).get("name", job_id))
            job_state = str(job.get("status", {}).get("state", job_state))

        if job_state in expected_states:
            print(f"[INFO] Prow Job <{job_id}> reached state <{job_state}>")
            break

        print(
            f"[INFO] Prow Job <{job_id}> state <{job_state}> is not in {expected_states}\n"
            "[INFO] Waiting before checking again..."
        )
        time.sleep(poll_seconds)

    # Archive the Prow job data locally
    (artifacts_dir / "prowjob.json").write_text(
        json.dumps(job, indent=2), encoding="utf-8"
    )
    return dict(job)


def wait_job_completion(
    job: Mapping[str, Any],
    *,
    poll_seconds: int = 90,
    max_seconds: int | None = None,
    artifacts_dir: str | Path | None = None,
    session: requests.Session | None = None,
) -> dict[str, Any]:
    """Wait for a Prow job to reach a completed state (success, failure, aborted, error)."""
    return wait_job_for_state(
        job,
        list(COMPLETED_STATES),
        poll_seconds=poll_seconds,
        max_seconds=max_seconds,
        artifacts_dir=artifacts_dir,
        session=session,
    )


def trigger_job(
    job_name: str,
    custom_envs: Mapping[str, str] | None = None,
    custom_annotations: Mapping[str, str] | None = None,
    *,
    triggered_by: str | None = None,
    session: requests.Session | None = None,
) -> dict[str, Any]:
    """
    Trigger a Prow job on OpenShift CI via Gangway.
    """
    if triggered_by is None:
        triggered_by = f"{os.getenv('JOB_BASE_NAME', '')}{os.getenv('BUILD_DISPLAY_NAME', '')}".strip()

    if not triggered_by:
        triggered_by = os.getenv(
            "TRIGGERED_BY", os.getenv("HOSTNAME", "gangway.py script")
        )

    job_request: dict[str, Any] = {
        "job_execution_type": "1",
        "pod_spec_options": {
            "annotations": {
                "triggered-by": triggered_by,
            },
        },
    }

    if custom_envs:
        job_request["pod_spec_options"]["envs"] = dict(custom_envs)

    if custom_annotations:
        job_request["pod_spec_options"]["annotations"].update(dict(custom_annotations))

    print(json.dumps(job_request, indent=4))

    job_trigger_url = f"{GANGWAY_API_URL}/executions/{job_name}"
    token = get_gangway_token()
    sess = session or requests.Session()

    env_keys = sorted((custom_envs or {}).keys())
    annotation_keys = sorted((custom_annotations or {}).keys())
    print(
        f"[INFO] Triggering Prow Job <{job_name}>"
        f" (triggered_by={triggered_by!r}, env_keys={env_keys}, annotation_keys={annotation_keys})"
    )

    try:
        resp = sess.post(
            job_trigger_url,
            headers={"Authorization": f"Bearer {token}"},
            json=job_request,
            timeout=60,
        )
        resp.raise_for_status()
    except requests.exceptions.HTTPError as err:
        auth_hint = "Check your Gangway token (GANGWAY_TOKEN) and permissions."
        _raise_for_http_error(
            err,
            action=f"Triggering Prow job <{job_name}> via Gangway",
            url=job_trigger_url,
            hints={401: auth_hint, 403: auth_hint},
        )
    except requests.exceptions.RequestException as err:
        _raise_for_network_error(
            err,
            action=f"Triggering Prow job <{job_name}> via Gangway",
            url=job_trigger_url,
        )

    gangway_info = resp.json()
    job_id = gangway_info.get("id")
    if not job_id:
        raise AppError(
            f"Unexpected Gangway response (missing 'id'): {gangway_info}",
            exit_code=1,
        )

    job_id_s = str(job_id).strip()
    job = _try_get_job_from_id(job_id_s, session=sess) or {
        "metadata": {"name": job_id_s},
        "status": {},
    }
    return job


def _ensure_gsutil_available() -> None:
    """Verify that gsutil is available in PATH."""
    if shutil.which("gsutil"):
        return

    raise RuntimeError(
        "gsutil is not available. Please install the Google Cloud SDK: "
        "https://cloud.google.com/sdk/docs/install"
    )


def process_job_results(
    job: Mapping[str, Any],
    *,
    artifacts_dir: str | Path | None = None,
) -> bool:
    """
    Process the results of a Prow job.

    Returns True for success, False otherwise.
    """
    state = str(job.get("status", {}).get("state", ""))
    return state == JobState.SUCCESS


def _parse_env_kv_pairs(raw_pairs: list[str] | None) -> dict[str, str]:
    """Parse KEY=VALUE pairs from CLI arguments into a dictionary."""
    if not raw_pairs:
        return {}

    envs: dict[str, str] = {}
    for raw in raw_pairs:
        s = (raw or "").strip()
        if s == "":
            continue
        if "=" not in s:
            raise AppError(
                f"Invalid -e/--env value <{raw}>; expected KEY=VALUE.",
                exit_code=2,
            )
        key, value = s.split("=", 1)
        key = key.strip()
        if key == "":
            raise AppError(
                f"Invalid -e/--env value <{raw}>; KEY must not be empty.",
                exit_code=2,
            )
        if key in envs:
            print(
                f"[WARN] Duplicate -e/--env key <{key}>; overriding previous value.",
                file=sys.stderr,
            )
        envs[key] = value
    return envs


def _write_job_info_file(job_info: dict[str, Any], out_path: Path) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "w") as f:
        yaml.safe_dump(job_info, f, default_flow_style=False)
    print(f"[INFO] Wrote job info to <{out_path.as_posix()}>")


@dataclass(frozen=True)
class CliArgs:
    show_config: bool = False
    trigger: str | None = None
    wait: bool = False
    env: list[str] | None = None
    dry_run: bool = False
    wait_job_id: str | None = None
    traceback: bool = False
    download_artifact: list[str] | None = None
    download_artifact_dir: list[str] | None = None
    artifacts_dir: str | None = None
    write_job_info_file: str | None = None
    poll_interval: int = 90


def _parse_args(argv: list[str] | None = None) -> CliArgs:
    p = argparse.ArgumentParser(
        description="Helpers to interact with OpenShift CI Prow/Gangway."
    )
    p.add_argument(
        "--show-config",
        action="store_true",
        help="Print configuration (URLs, token fingerprint).",
    )
    p.add_argument(
        "--trigger", metavar="JOB_NAME", help="Trigger a Prow job via Gangway."
    )
    p.add_argument(
        "-e",
        "--env",
        action="append",
        metavar="KEY=VALUE",
        help="Custom env vars for --trigger (repeatable). Example: -e KEY=VALUE -e foo=bar",
    )
    p.add_argument(
        "--dry-run",
        action="store_true",
        help="Simulate execution without triggering jobs or writing local artifacts.",
    )
    p.add_argument(
        "--wait",
        action="store_true",
        help="With --trigger, wait for the job to finish (and then download artifacts if requested).",
    )
    p.add_argument(
        "--wait-job-id",
        metavar="PROWJOB_ID",
        help="Wait for completion of a ProwJob by ID.",
    )
    p.add_argument(
        "--traceback",
        action="store_true",
        help="Print full traceback on errors (debugging).",
    )
    p.add_argument(
        "--download-artifact",
        action="append",
        metavar="REL_PATH",
        help=(
            "Download a job artifact by relative path (repeatable). "
            "Supports glob patterns; a trailing '/' implies recursive download. "
            "Example: --download-artifact build-log.txt --download-artifact artifacts/**/junit*.xml"
        ),
    )
    p.add_argument(
        "--download-artifact-dir",
        action="append",
        metavar="REL_DIR",
        help=(
            "Download all objects under an artifact directory/prefix (repeatable). "
            "Supports glob patterns; a trailing '/' implies recursive download. "
            "Example: --download-artifact-dir artifacts/ (requires job status.url)."
        ),
    )
    p.add_argument(
        "--artifacts-dir",
        default="artifacts",
        metavar="DIR",
        help="Destination directory for downloaded artifacts and archived job data (default: ./artifacts).",
    )
    p.add_argument(
        "--write-job-info-file",
        metavar="FILE",
        help="Write job information (ID, URLs) to a YAML file.",
    )
    p.add_argument(
        "--poll-interval",
        type=int,
        default=90,
        metavar="SECONDS",
        help="Polling interval in seconds when waiting for job completion (default: 90).",
    )
    ns = p.parse_args(argv)
    return CliArgs(
        show_config=ns.show_config,
        trigger=ns.trigger,
        wait=ns.wait,
        env=ns.env,
        dry_run=ns.dry_run,
        wait_job_id=ns.wait_job_id,
        traceback=ns.traceback,
        download_artifact=ns.download_artifact,
        download_artifact_dir=ns.download_artifact_dir,
        artifacts_dir=ns.artifacts_dir,
        write_job_info_file=ns.write_job_info_file,
        poll_interval=ns.poll_interval,
    )


def _download_artifacts_if_requested(
    args: CliArgs,
    job: Mapping[str, Any],
    artifacts_dir: Path,
    session: requests.Session,
) -> None:
    """Download artifacts if requested via CLI flags."""
    if args.download_artifact:
        download_job_artifacts(
            job,
            args.download_artifact,
            outdir=artifacts_dir,
            session=session,
        )
    if args.download_artifact_dir:
        download_job_artifact_dirs(
            job,
            args.download_artifact_dir,
            outdir=artifacts_dir,
            session=session,
        )


def _handle_show_config(artifacts_dir: Path) -> None:
    """Display current configuration."""
    token = os.getenv("GANGWAY_TOKEN")
    if token:
        print("GANGWAY_TOKEN (truncated): ", get_truncated_hashed(token))
    else:
        print("GANGWAY_TOKEN (truncated): <unset>")
    print(f"PROW_URL: {PROW_URL}")
    print(f"PROW_GCS_WEB_URL: {PROW_GCS_WEB_URL}")
    print(f"GANGWAY_API_URL: {GANGWAY_API_URL}")
    print(f"GANGWAY_SECRET_NAME: {GANGWAY_SECRET_NAME}")
    print(f"ARTIFACTS_DIR: {artifacts_dir.as_posix()}")


def _handle_trigger(
    args: CliArgs,
    session: requests.Session,
    artifacts_dir: Path,
) -> int:
    """Handle --trigger command."""
    job_name = (args.trigger or "").strip()
    if not job_name:
        raise AppError("--trigger job name must not be empty.", exit_code=2)

    custom_envs = _parse_env_kv_pairs(args.env)

    if args.dry_run:
        env_kv = ", ".join(f"{k}={v}" for k, v in sorted(custom_envs.items()))
        print(
            f"[INFO] Dry-run: would trigger Prow Job <{job_name}> "
            f"via Gangway URL: <{GANGWAY_API_URL}/executions/{job_name}>"
        )
        print(f"[INFO] Dry-run: envs=[{env_kv}]")
        if args.wait:
            print("[INFO] Dry-run: would wait for job completion.")
        return 0

    job = trigger_job(job_name, custom_envs=custom_envs, session=session)
    job_id = str(job.get("metadata", {}).get("name", "")).strip()
    if not job_id:
        raise AppError("Triggered job, but did not get a ProwJob ID back.", exit_code=1)

    _print_job_details(job_id=job_id, job=job)

    if not args.wait:
        if args.write_job_info_file:
            info = {
                "prowJobId": job_id,
                "prowJobUrl": _job_url(job) or "",
                "prowJobYamlUrl": _prowjob_yaml_url(job_id),
            }
            _write_job_info_file(info, Path(args.write_job_info_file))
        return 0

    final = wait_job_completion(
        job,
        session=session,
        artifacts_dir=artifacts_dir,
        poll_seconds=args.poll_interval,
    )
    _download_artifacts_if_requested(args, final, artifacts_dir, session)
    return 0 if process_job_results(final, artifacts_dir=artifacts_dir) else 1


def _handle_wait_job(
    args: CliArgs,
    session: requests.Session,
    artifacts_dir: Path,
) -> int:
    """Handle --wait-job-id command."""
    job_id_arg = (args.wait_job_id or "").strip()
    if not job_id_arg:
        raise AppError("--wait-job-id must not be empty.", exit_code=2)

    if args.dry_run:
        job = get_job_from_id(job_id_arg, session=session)
        job_id = str(job.get("metadata", {}).get("name", job_id_arg)).strip()
        _print_job_details(job_id=job_id or job_id_arg, job=job)
        return 0

    job = get_job_from_id(job_id_arg, session=session)
    final = wait_job_completion(
        job,
        session=session,
        artifacts_dir=artifacts_dir,
        poll_seconds=args.poll_interval,
    )
    _download_artifacts_if_requested(args, final, artifacts_dir, session)
    ok = process_job_results(final, artifacts_dir=artifacts_dir)

    if args.write_job_info_file:
        info = {
            "prowJobId": job_id_arg,
            "prowJobUrl": _job_url(final) or "",
            "prowJobYamlUrl": _prowjob_yaml_url(job_id_arg),
            "prowJobState": final.get("status", {}).get("state", ""),
            "prowJobStartTime": final.get("status", {}).get("startTime", ""),
            "prowJobCompletionTime": final.get("status", {}).get("completionTime", ""),
            "prowJobPendingTime": final.get("status", {}).get("pendingTime", ""),
        }
        _write_job_info_file(info, Path(args.write_job_info_file))

    return 0 if ok else 1


def main() -> None:
    """CLI entry point."""
    args = _parse_args()

    try:
        artifacts_dir = Path(args.artifacts_dir or "artifacts")
        if not args.dry_run:
            artifacts_dir.mkdir(parents=True, exist_ok=True)

        has_trigger = args.trigger is not None
        has_wait_job = args.wait_job_id is not None

        # Validate flag combinations
        if has_trigger and has_wait_job:
            raise AppError(
                "--trigger and --wait-job-id cannot be used together.", exit_code=2
            )

        if args.env and not has_trigger:
            raise AppError("-e/--env can only be used with --trigger.", exit_code=2)

        if args.dry_run and (args.download_artifact or args.download_artifact_dir):
            raise AppError(
                "Artifact download flags cannot be used with --dry-run.",
                exit_code=2,
            )

        if (
            has_trigger
            and (args.download_artifact or args.download_artifact_dir)
            and not args.wait
        ):
            raise AppError(
                "Artifact download flags require --wait when used with --trigger.",
                exit_code=2,
            )

        # Show config if requested or if no action specified
        if args.show_config or (not has_trigger and not has_wait_job):
            _handle_show_config(artifacts_dir)

        sess = requests.Session()

        # Dispatch to command handlers
        exit_code: int = 0
        if has_trigger:
            exit_code = _handle_trigger(args, sess, artifacts_dir)
        elif has_wait_job:
            exit_code = _handle_wait_job(args, sess, artifacts_dir)

        raise SystemExit(exit_code)

    except AppError as err:
        out = sys.stderr if getattr(err, "print_to_stderr", True) else sys.stdout
        print(f"[ERROR] {err}", file=out)
        raise SystemExit(err.exit_code)

    except KeyboardInterrupt:
        print("[ERROR] Interrupted.", file=sys.stderr)
        raise SystemExit(130)

    except Exception as err:
        if args.traceback:
            raise
        print(f"[ERROR] Unexpected error: {err}", file=sys.stderr)
        print(
            "[ERROR] Re-run with --traceback for a full stack trace.", file=sys.stderr
        )
        raise SystemExit(1)


if __name__ == "__main__":
    main()
