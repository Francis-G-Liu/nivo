#!/usr/bin/env python3
"""Generate AltStore/Zeus/SideStore/Feather/ESign compatible source JSON files from GitHub Releases."""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

TAG_RE = re.compile(r"^local-v(\d+\.\d+\.\d+)-(\d+)$")
REPO_DEFAULT = "Francis-G-Liu/nivo"
BRANCH_DEFAULT = "zeus-source"
ICON_URL_TEMPLATE = "https://raw.githubusercontent.com/{repo}/{branch}/icon.png"
SOURCE_URL_TEMPLATE = "https://raw.githubusercontent.com/{repo}/{branch}/{filename}"
RELEASE_URL_TEMPLATE = "https://github.com/{repo}/releases/tag/{tag}"


def fetch_releases(repo: str, limit: int) -> list[dict]:
    cmd = [
        "gh", "api",
        f"repos/{repo}/releases?per_page={limit}",
    ]
    out = subprocess.check_output(cmd, text=True)
    data = json.loads(out)
    if not isinstance(data, list):
        raise RuntimeError(f"Expected list from GitHub API, got {type(data).__name__}")
    return data


def clean_notes(body: str | None, fallback: str) -> str:
    text = (body or "").strip()
    if not text:
        return fallback
    # Strip markdown headings/bullets lightly so stores display compact readable text.
    lines = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("## "):
            line = line[3:].strip() + ":"
        elif line.startswith("### "):
            line = line[4:].strip() + ":"
        lines.append(line)
    compact = "\n".join(lines)
    if len(compact) > 2000:
        compact = compact[:1997].rstrip() + "..."
    return compact


def extract_sha256(asset: dict) -> str | None:
    digest = asset.get("digest") or ""
    if isinstance(digest, str) and digest.startswith("sha256:"):
        value = digest[len("sha256:"):].strip().lower()
        if len(value) == 64:
            return value
    return None


def build_versions(releases: list[dict], asset_name: str, limit: int) -> list[dict]:
    candidates: list[tuple[int, dict]] = []
    for rel in releases:
        if rel.get("draft"):
            continue
        tag = rel.get("tag_name") or ""
        m = TAG_RE.match(tag)
        if not m:
            continue
        version_str, build_str = m.group(1), m.group(2)
        assets = rel.get("assets") or []
        asset = next((a for a in assets if a.get("name") == asset_name), None)
        if not asset:
            continue
        url = asset.get("browser_download_url")
        size = asset.get("size")
        if not url or not isinstance(size, int) or size <= 0:
            continue
        date = rel.get("published_at") or rel.get("created_at") or ""
        title = rel.get("name") or f"Nivo {version_str} ({build_str})"
        entry: dict = {
            "version": version_str,
            "buildVersion": build_str,
            "date": date,
            "localizedDescription": clean_notes(rel.get("body"), title),
            "downloadURL": url,
            "size": size,
            "minOSVersion": "18.0",
        }
        sha = extract_sha256(asset)
        if sha:
            entry["sha256"] = sha
        candidates.append((int(build_str), entry))
    candidates.sort(key=lambda item: item[0], reverse=True)
    return [entry for _, entry in candidates[:limit]]


def build_source(
    repo: str,
    branch: str,
    filename: str,
    edition: str,
    versions: list[dict],
) -> dict:
    if not versions:
        raise RuntimeError(f"No matching releases found for edition '{edition}'")
    latest = versions[0]
    icon_url = ICON_URL_TEMPLATE.format(repo=repo, branch=branch)
    source_url = SOURCE_URL_TEMPLATE.format(repo=repo, branch=branch, filename=filename)
    is_external = edition == "external"
    source_name = "Nivo Source (External)" if is_external else "Nivo Source"
    source_id = "com.francisliu.nivo.source.external" if is_external else "com.francisliu.nivo.source"
    subtitle = (
        "Unsigned Nivo test builds without packet-tunnel extension"
        if is_external
        else "Unsigned Nivo test builds with local tunnel extension"
    )
    app_desc = (
        "Nivo iPhone app (external edition, no packet-tunnel extension — suited for free Apple ID / sideloading). "
        "Unsigned IPA; re-sign with Zeus, AltStore, SideStore, Feather, ESign, or Nivo Setup."
        if is_external
        else "Nivo iPhone app (local edition, includes NivoTunnel packet-tunnel extension). "
        "Unsigned IPA; re-sign with Zeus, AltStore, SideStore, Feather, ESign, or Nivo Setup."
    )
    latest_news = {
        "title": f"Nivo {latest['version']} ({latest['buildVersion']})",
        "identifier": f"nivo-{edition}-{latest['buildVersion']}",
        "caption": subtitle,
        "date": latest["date"],
        "tintColor": "#303456",
        "notify": True,
        "url": RELEASE_URL_TEMPLATE.format(
            repo=repo, tag=f"local-v{latest['version']}-{latest['buildVersion']}"
        ),
        "appID": "com.francisliu.nivo",
    }
    app = {
        "name": "Nivo",
        "bundleIdentifier": "com.francisliu.nivo",
        "developerName": "Francis-G-Liu",
        "subtitle": subtitle,
        "localizedDescription": app_desc,
        "iconURL": icon_url,
        "tintColor": "#303456",
        "category": "utilities",
        # Mirror latest fields at app level for older AltStore/ESign/Zeus parsers.
        "version": latest["version"],
        "versionDate": latest["date"],
        "versionDescription": latest["localizedDescription"],
        "downloadURL": latest["downloadURL"],
        "size": latest["size"],
        "versions": versions,
        "appPermissions": {
            "entitlements": [],
            "privacy": {},
        },
    }
    return {
        "name": source_name,
        "identifier": source_id,
        "subtitle": subtitle,
        "description": f"Automated GitHub Release feed for {repo} ({edition} unsigned builds).",
        "iconURL": icon_url,
        "website": f"https://github.com/{repo}",
        "tintColor": "#303456",
        "sourceURL": source_url,
        "featuredApps": ["com.francisliu.nivo"],
        "apps": [app],
        "news": [latest_news],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=REPO_DEFAULT)
    parser.add_argument("--branch", default=BRANCH_DEFAULT)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--limit", type=int, default=15, help="Max versions per source")
    parser.add_argument("--fetch-limit", type=int, default=50, help="Releases fetched from GitHub")
    args = parser.parse_args()

    releases = fetch_releases(args.repo, args.fetch_limit)
    args.out_dir.mkdir(parents=True, exist_ok=True)

    specs = [
        ("local", "Nivo-unsigned.ipa", "source.json"),
        ("external", "Nivo-external-unsigned.ipa", "source-external.json"),
    ]
    for edition, asset_name, filename in specs:
        versions = build_versions(releases, asset_name, args.limit)
        source = build_source(args.repo, args.branch, filename, edition, versions)
        target = args.out_dir / filename
        target.write_text(json.dumps(source, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        latest = versions[0]
        print(
            f"wrote {target}: {len(versions)} versions, latest {latest['version']} ({latest['buildVersion']})"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
