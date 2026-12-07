#!/usr/bin/env python3
"""Snapshot Canopy Audio's GitHub numbers into CSV files, once a day.

GitHub only keeps a running download total per release file and 14 days of traffic,
so this keeps the history: run daily, it appends today's numbers and rebuilds a summary.

Usage: record-stats.py OUT_DIR
Env:   GITHUB_REPOSITORY (owner/repo), GITHUB_TOKEN (releases + stars),
       TRAFFIC_TOKEN (optional; a token with Administration: read, needed for views/clones/referrers)
"""
import csv, datetime as dt, json, os, sys, urllib.error, urllib.request

REPO = os.environ.get("GITHUB_REPOSITORY", "dijon-tech/canopyaudio")
API = "https://api.github.com/repos/" + REPO
TODAY = dt.datetime.now(dt.timezone.utc).date().isoformat()


def get(path, token):
    req = urllib.request.Request(API + path, headers={
        "Accept": "application/vnd.github+json", "User-Agent": "canopy-stats",
        **({"Authorization": "Bearer " + token} if token else {})})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def read_rows(path):
    if not os.path.exists(path):
        return []
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


def write_rows(path, fields, rows):
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(rows)


def snapshot(path, fields, new_rows):
    """Replace today's rows (so re-runs on the same day don't double up), keep the rest."""
    rows = [r for r in read_rows(path) if r["date"] != TODAY] + new_rows
    rows.sort(key=lambda r: tuple(r[k] for k in fields[:3]))
    write_rows(path, fields, rows)
    return rows


def upsert_daily(path, items):
    """Traffic comes as 14 daily buckets; keep every day we've ever seen, newest value wins."""
    rows = {r["date"]: r for r in read_rows(path)}
    for it in items:
        d = it["timestamp"][:10]
        rows[d] = {"date": d, "count": it["count"], "uniques": it["uniques"]}
    out = [rows[d] for d in sorted(rows)]
    write_rows(path, ["date", "count", "uniques"], out)
    return out


def kind(asset):
    if asset.endswith("-usb.zip"):
        return "usb-zip"
    if asset.endswith(".sha256"):
        return "checksum"
    if asset == "install-canopy.sh":
        return "installer"
    return "other"


def main(out):
    os.makedirs(out, exist_ok=True)
    tok = os.environ.get("GITHUB_TOKEN", "")
    ttok = os.environ.get("TRAFFIC_TOKEN", "")

    # release downloads (cumulative counts, one row per file per day)
    releases, page = [], 1
    while True:
        batch = get(f"/releases?per_page=100&page={page}", tok)
        releases += batch
        if len(batch) < 100:
            break
        page += 1
    dl = []
    for r in releases:
        if r["draft"]:
            continue
        for a in r["assets"]:
            dl.append({"date": TODAY, "tag": r["tag_name"], "asset": a["name"], "kind": kind(a["name"]),
                       "prerelease": str(r["prerelease"]).lower(), "downloads": a["download_count"],
                       "published": r["published_at"][:10]})
    dl_rows = snapshot(f"{out}/downloads.csv",
                       ["date", "tag", "asset", "kind", "prerelease", "downloads", "published"], dl)

    repo = get("", tok)
    snapshot(f"{out}/repo.csv", ["date", "stars", "forks", "watchers", "open_issues"],
             [{"date": TODAY, "stars": repo["stargazers_count"], "forks": repo["forks_count"],
               "watchers": repo["subscribers_count"], "open_issues": repo["open_issues_count"]}])

    views = clones = None
    if ttok:
        try:
            views = upsert_daily(f"{out}/views.csv", get("/traffic/views", ttok)["views"])
            clones = upsert_daily(f"{out}/clones.csv", get("/traffic/clones", ttok)["clones"])
            snapshot(f"{out}/referrers.csv", ["date", "referrer", "count", "uniques"],
                     [{"date": TODAY, "referrer": x["referrer"], "count": x["count"], "uniques": x["uniques"]}
                      for x in get("/traffic/popular/referrers", ttok)])
            snapshot(f"{out}/paths.csv", ["date", "path", "count", "uniques"],
                     [{"date": TODAY, "path": x["path"], "count": x["count"], "uniques": x["uniques"]}
                      for x in get("/traffic/popular/paths", ttok)])
        except urllib.error.HTTPError as e:
            print(f"traffic skipped: HTTP {e.code} (TRAFFIC_TOKEN needs Administration: read on this repo)")
    else:
        print("traffic skipped: no TRAFFIC_TOKEN secret")

    summarize(out, dl_rows, repo, views, clones)


def summarize(out, dl_rows, repo, views, clones):
    today = [r for r in dl_rows if r["date"] == TODAY]
    dates = sorted({r["date"] for r in dl_rows})
    prev_day = dates[-2] if len(dates) > 1 else None
    week_ago = (dt.date.fromisoformat(TODAY) - dt.timedelta(days=7)).isoformat()
    base_week = max([d for d in dates if d <= week_ago], default=None)

    def total(rows, k, stable_only=False):
        return sum(int(r["downloads"]) for r in rows
                   if r["kind"] == k and (not stable_only or r["prerelease"] == "false"))

    def on(day):
        return [r for r in dl_rows if r["date"] == day] if day else []

    L = [f"# Canopy Audio stats — {TODAY}", "",
         "Updated daily by `.github/workflows/stats.yml`. Raw history is in the CSV files on this branch.", "",
         f"**Stars** {repo['stargazers_count']} · **Forks** {repo['forks_count']} · "
         f"**Watchers** {repo['subscribers_count']} · **Open issues** {repo['open_issues_count']}", "",
         "## Downloads", "",
         "| | All time | Last day | Last 7 days |", "|---|---|---|---|"]
    for k, label in [("usb-zip", "USB zips (≈ new installs)"),
                     ("installer", "install-canopy.sh (one-line installs + box updates)"),
                     ("checksum", "install-canopy.sh.sha256 (≈ update-button runs)")]:
        t = total(today, k)
        d1 = t - total(on(prev_day), k) if prev_day else "—"
        d7 = t - total(on(base_week), k) if base_week else "—"
        L.append(f"| {label} | {t} | {d1} | {d7} |")
    L += ["", "## By release (stable releases)", "", "| Release | Published | USB zip | Installer |",
          "|---|---|---|---|"]
    tags = {}
    for r in today:
        if r["prerelease"] == "false":
            tags.setdefault((r["published"], r["tag"]), {})[r["kind"]] = r["downloads"]
    for (pub, tag), v in sorted(tags.items(), reverse=True):
        L.append(f"| {tag} | {pub} | {v.get('usb-zip', 0)} | {v.get('installer', 0)} |")
    if views:
        last14 = views[-14:]
        L += ["", "## Repo page traffic (last 14 days)", "",
              f"Views {sum(int(r['count']) for r in last14)} "
              f"(unique visitors per day summed: {sum(int(r['uniques']) for r in last14)}) · "
              f"Clones {sum(int(r['count']) for r in (clones or [])[-14:])}",
              "", "See `referrers.csv` for where visitors came from."]
    else:
        L += ["", "_Page views, clones and referrers are off: add a `TRAFFIC_TOKEN` secret to turn them on._"]
    L += ["", "Note: your own boxes count too. Each update-button run downloads `install-canopy.sh` "
          "and its `.sha256`, so the USB zip count is the best guide to new installs from the zip."]
    with open(f"{out}/README.md", "w") as f:
        f.write("\n".join(L) + "\n")
    print("\n".join(L))


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "stats")
