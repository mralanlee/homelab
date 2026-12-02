"""Create or update OpenObserve functions, pipelines and dashboards from the
JSON files next to this script. Run by the PostSync Job (templates/provision.yaml).

File name prefix says what a file is: function-*, pipeline-*, dashboard-*.
Objects are matched by name (dashboards by title), so a rename makes a new one.
"""
import base64, glob, json, os, sys, urllib.error, urllib.request

API = f"{os.environ['OO_URL']}/api/{os.environ.get('OO_ORG', 'default')}"
AUTH = "Basic " + base64.b64encode(
    f"{os.environ['OO_USER']}:{os.environ['OO_PASSWORD']}".encode()).decode()
HERE = os.path.dirname(os.path.abspath(__file__))


def call(method, path, body=None):
    req = urllib.request.Request(
        API + path, method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={"Authorization": AUTH, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as res:
            return json.load(res)
    except urllib.error.HTTPError as err:
        sys.exit(f"{method} {path}: HTTP {err.code} {err.read().decode()[:500]}")


def load(prefix):
    for path in sorted(glob.glob(os.path.join(HERE, prefix + "-*.json"))):
        with open(path) as f:
            yield os.path.basename(path), json.load(f)


# Functions first: a pipeline names the function it runs.
existing = {f["name"] for f in call("GET", "/functions")["list"]}
for name, fn in load("function"):
    if fn["name"] in existing:
        call("PUT", f"/functions/{fn['name']}", fn)
    else:
        call("POST", "/functions", fn)
    print("function", fn["name"], "ok")

existing = {p["name"]: p for p in call("GET", "/pipelines")["list"]}
for name, pipe in load("pipeline"):
    old = existing.get(pipe["name"])
    if old:
        call("PUT", "/pipelines", {**pipe, "pipeline_id": old["pipeline_id"],
                                    "version": old["version"]})
    else:
        call("POST", "/pipelines", pipe)
    print("pipeline", pipe["name"], "ok")

existing = {d["title"]: d for d in call("GET", "/dashboards")["dashboards"]}
for name, dash in load("dashboard"):
    old = existing.get(dash["title"])
    if old:
        dash["dashboardId"] = old["dashboard_id"]
        call("PUT", f"/dashboards/{old['dashboard_id']}"
                    f"?folder={old['folder_id']}&hash={old['hash']}", dash)
    else:
        call("POST", "/dashboards?folder=default", dash)
    print("dashboard", dash["title"], "ok")
