#!/usr/bin/env python3
"""A small stand-in for the Dropbox and Microsoft Graph (OneDrive) APIs, for Parallax's self-tests.

    python3 scripts/fake_cloud.py [port] [folder]

Files live in <folder>/dropbox and <folder>/onedrive. Any refresh token is accepted; access tokens expire after
a few seconds so the app has to refresh them, listings come back in small pages, and every 25th Dropbox call is
rate-limited, so those code paths get exercised too. The first append of each Dropbox upload session and the second
chunk of each OneDrive upload session are stored but answered with a server error, as if the reply was lost, so
the app has to find out where to resume. GET /stats reports how many token refreshes there were. Only what
Parallax uses is implemented.
"""
import json, os, shutil, sys, tempfile, threading, time, uuid, urllib.parse
from datetime import datetime, timezone
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8790
ROOT = sys.argv[2] if len(sys.argv) > 2 else tempfile.mkdtemp(prefix="fake-cloud-")
TOKEN_LIFETIME = 4
PAGE = 2
lock = threading.Lock()
tokens = {}      # access token -> expiry
sessions = {}    # upload session id -> (provider, temp path, target, mtime)
downloads = {}   # pre-authorised download id -> file path
calls = {"dropbox": 0, "refresh": 0}
flaked = set()   # upload sessions that have already had their one lost reply

for p in ("dropbox", "onedrive"):
    os.makedirs(os.path.join(ROOT, p), exist_ok=True)


def iso(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(s):
    s = s.replace("Z", "+00:00")
    return datetime.fromisoformat(s).timestamp()


def local(provider, path):
    parts = [p for p in path.split("/") if p not in ("", ".", "..")]
    return os.path.join(ROOT, provider, *parts)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    # --- plumbing

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def send(self, code, obj=None, raw=None, headers=None):
        data = raw if raw is not None else (json.dumps(obj).encode() if obj is not None else b"")
        self.send_response(code)
        self.send_header("Content-Type", "application/json" if raw is None else "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def authorized(self):
        h = self.headers.get("Authorization", "")
        tok = h[7:] if h.startswith("Bearer ") else ""
        with lock:
            ok = tokens.get(tok, 0) > time.time()
        if not ok:
            self.send(401, {"error_summary": "expired_access_token/", "error": {"code": "InvalidAuthenticationToken", "message": "expired"}})
        return ok

    def token(self, form):
        if form.get("grant_type") == "refresh_token" and form.get("refresh_token"):
            refresh = form["refresh_token"]
            with lock:
                calls["refresh"] += 1
            time.sleep(0.3)  # long enough for parallel requests to pile up behind one refresh
        elif form.get("grant_type") == "authorization_code" and form.get("code") == "test-code":
            refresh = "test-refresh"
        else:
            return self.send(400, {"error": "invalid_grant", "error_description": "bad grant"})
        access = "acc-" + uuid.uuid4().hex[:12]
        with lock:
            tokens[access] = time.time() + TOKEN_LIFETIME
        self.send(200, {"access_token": access, "expires_in": TOKEN_LIFETIME, "refresh_token": refresh, "token_type": "bearer"})

    # --- routing

    def do_POST(self):
        self.route("POST")

    def do_GET(self):
        self.route("GET")

    def do_PUT(self):
        self.route("PUT")

    def do_DELETE(self):
        self.route("DELETE")

    def do_PATCH(self):
        self.route("PATCH")

    def route(self, method):
        url = urllib.parse.urlsplit(self.path)
        path = url.path
        try:
            if path in ("/oauth2/authorize", "/authorize"):
                # Stands in for the user signing in: straight back to the app with a code.
                q = dict(urllib.parse.parse_qsl(url.query))
                back = q["redirect_uri"] + "?" + urllib.parse.urlencode({"code": "test-code", "state": q.get("state", "")})
                self.send_response(302)
                self.send_header("Location", back)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            if path in ("/oauth2/token", "/token"):
                form = dict(urllib.parse.parse_qsl(self.body().decode()))
                return self.token(form)
            if path == "/stats":
                with lock:
                    return self.send(200, dict(calls))
            if path.startswith("/dl/"):
                return self.download_link(path[4:])
            if path.startswith("/up/"):
                return self.graph_chunk(method, path[4:])
            if path.startswith("/2/"):
                return self.dropbox(path[3:])
            if path.startswith("/v1.0/"):
                return self.graph(method, path[6:], urllib.parse.parse_qs(url.query))
            self.send(404, {"error": "no route"})
        except Exception as e:  # surface bugs as 500s
            self.send(500, {"error_summary": "internal/" + repr(e)})

    # --- Dropbox

    def dropbox(self, endpoint):
        with lock:
            calls["dropbox"] += 1
            limited = calls["dropbox"] % 25 == 0
        if limited:
            self.body()
            return self.send(429, {"error_summary": "too_many_requests/"}, headers={"Retry-After": "1"})
        if not self.authorized():
            self.body()
            return
        arg_header = self.headers.get("Dropbox-API-Arg")
        raw = self.body()
        args = json.loads(arg_header) if arg_header else (json.loads(raw) if raw and raw != b"null" else {})
        conflict = lambda: self.send(409, {"error_summary": "path/conflict/folder/"})
        missing = lambda: self.send(409, {"error_summary": "path/not_found/"})

        if endpoint == "users/get_current_account":
            return self.send(200, {"email": "tester@example.com", "name": {"display_name": "Tester"}})
        if endpoint in ("files/list_folder", "files/list_folder/continue"):
            if endpoint.endswith("continue"):
                p, offset = json.loads(args["cursor"])
            else:
                p, offset = args["path"], 0
            d = local("dropbox", p)
            if not os.path.isdir(d):
                return missing()
            names = sorted(os.listdir(d))
            page = names[offset:offset + PAGE]
            entries = []
            for n in page:
                f = os.path.join(d, n)
                if os.path.isdir(f):
                    entries.append({".tag": "folder", "name": n, "path_display": p + "/" + n})
                else:
                    st = os.stat(f)
                    entries.append({".tag": "file", "name": n, "path_display": p + "/" + n, "size": st.st_size,
                                    "client_modified": iso(st.st_mtime), "server_modified": iso(time.time())})
            more = offset + PAGE < len(names)
            return self.send(200, {"entries": entries, "has_more": more, "cursor": json.dumps([p, offset + PAGE])})
        if endpoint == "files/download":
            f = local("dropbox", args["path"])
            if not os.path.isfile(f):
                return missing()
            with open(f, "rb") as h:
                return self.send(200, raw=h.read())
        if endpoint == "files/upload":
            return self.dropbox_commit(args, raw)
        if endpoint == "files/upload_session/start":
            sid = uuid.uuid4().hex
            tmp = os.path.join(ROOT, "tmp-" + sid)
            with open(tmp, "wb") as h:
                h.write(raw)
            sessions[sid] = tmp
            return self.send(200, {"session_id": sid})
        if endpoint in ("files/upload_session/append_v2", "files/upload_session/finish"):
            c = args["cursor"]
            tmp = sessions[c["session_id"]]
            if os.path.getsize(tmp) != c["offset"]:
                wrong = {".tag": "incorrect_offset", "correct_offset": os.path.getsize(tmp)}
                if endpoint.endswith("finish"):
                    wrong = {".tag": "lookup_failed", "lookup_failed": wrong}
                return self.send(409, {"error_summary": "incorrect_offset/", "error": wrong})
            with open(tmp, "ab") as h:
                h.write(raw)
            if endpoint.endswith("append_v2") and c["session_id"] not in flaked:
                flaked.add(c["session_id"])
                return self.send(500, {"error_summary": "internal_error/"})
            if endpoint.endswith("finish"):
                with open(tmp, "rb") as h:
                    data = h.read()
                os.remove(tmp)
                return self.dropbox_commit(args["commit"], data)
            return self.send(200, None)
        if endpoint == "files/create_folder_v2":
            d = local("dropbox", args["path"])
            if os.path.exists(d):
                return conflict()
            os.makedirs(d)
            return self.send(200, {"metadata": {"name": os.path.basename(d)}})
        if endpoint == "files/delete_v2":
            f = local("dropbox", args["path"])
            if not os.path.exists(f):
                return missing()
            shutil.rmtree(f) if os.path.isdir(f) else os.remove(f)
            return self.send(200, {"metadata": {}})
        if endpoint == "files/move_v2":
            a, b = local("dropbox", args["from_path"]), local("dropbox", args["to_path"])
            if not os.path.exists(a):
                return missing()
            if os.path.exists(b):
                return self.send(409, {"error_summary": "to/conflict/file/"})
            os.rename(a, b)
            return self.send(200, {"metadata": {}})
        self.send(400, {"error_summary": "unknown endpoint " + endpoint})

    def dropbox_commit(self, args, data):
        f = local("dropbox", args["path"])
        if not os.path.isdir(os.path.dirname(f)):
            os.makedirs(os.path.dirname(f))
        with open(f, "wb") as h:
            h.write(data)
        if "client_modified" in args:
            t = parse_iso(args["client_modified"])
            os.utime(f, (t, t))
        self.send(200, {"name": os.path.basename(f), "size": len(data)})

    # --- Microsoft Graph

    def graph_item(self, rest):
        """'me/drive/root', 'me/drive/root:/a/b:/children' -> (path, suffix)"""
        base = "me/drive/root"
        rest = rest[len(base):]
        if rest == "" or rest.startswith("/"):
            return "/", rest
        rest = rest[2:]  # ":/"
        if ":" in rest:
            p, suffix = rest.split(":", 1)
        else:
            p, suffix = rest, ""
        return "/" + urllib.parse.unquote(p), suffix

    def meta(self, p):
        f = local("onedrive", p)
        st = os.stat(f)
        m = {"id": "id:" + p, "name": os.path.basename(f) or "root", "size": st.st_size if os.path.isfile(f) else 0,
             "lastModifiedDateTime": iso(time.time()), "fileSystemInfo": {"lastModifiedDateTime": iso(st.st_mtime)}}
        if os.path.isdir(f):
            m["folder"] = {"childCount": len(os.listdir(f))}
        else:
            m["file"] = {}
            did = uuid.uuid4().hex
            downloads[did] = f
            m["@microsoft.graph.downloadUrl"] = "http://%s/dl/%s" % (self.headers.get("Host"), did)
        return m

    def graph(self, method, rest, query):
        raw = self.body()
        if not self.authorized():
            return
        missing = lambda: self.send(404, {"error": {"code": "itemNotFound", "message": "The resource could not be found."}})
        if rest.startswith("me") and not rest.startswith("me/drive"):
            return self.send(200, {"mail": "tester@example.com", "displayName": "Tester"})
        p, suffix = self.graph_item(rest)
        f = local("onedrive", p)
        if p.startswith("/id:"):  # never produced; ids are only used in parentReference
            return missing()
        if suffix == "/children" and method == "GET":
            if not os.path.isdir(f):
                return missing()
            names = sorted(os.listdir(f))
            skip = int(query.get("skip", ["0"])[0])
            page = names[skip:skip + PAGE]
            out = {"value": [self.meta(p.rstrip("/") + "/" + n) for n in page]}
            if skip + PAGE < len(names):
                q = urllib.parse.urlencode({"skip": skip + PAGE})
                out["@odata.nextLink"] = "http://%s/v1.0/%s?%s" % (self.headers.get("Host"), rest, q)
            return self.send(200, out)
        if suffix == "/children" and method == "POST":
            body = json.loads(raw)
            d = os.path.join(f, body["name"])
            if os.path.exists(d):
                return self.send(409, {"error": {"code": "nameAlreadyExists", "message": "exists"}})
            os.makedirs(d)
            return self.send(201, self.meta(p.rstrip("/") + "/" + body["name"]))
        if suffix == "/content" and method == "PUT":
            with open(f, "wb") as h:
                h.write(raw)
            return self.send(201, self.meta(p))
        if suffix == "/createUploadSession":
            item = json.loads(raw).get("item", {})
            mtime = item.get("fileSystemInfo", {}).get("lastModifiedDateTime")
            sid = uuid.uuid4().hex
            tmp = os.path.join(ROOT, "tmp-" + sid)
            open(tmp, "wb").close()
            sessions[sid] = (tmp, f, mtime)
            return self.send(200, {"uploadUrl": "http://%s/up/%s" % (self.headers.get("Host"), sid)})
        if suffix == "" and method == "GET":
            if not os.path.exists(f):
                return missing()
            return self.send(200, self.meta(p))
        if suffix == "" and method == "DELETE":
            if not os.path.exists(f):
                return missing()
            shutil.rmtree(f) if os.path.isdir(f) else os.remove(f)
            return self.send(204)
        if suffix == "" and method == "PATCH":
            if not os.path.exists(f):
                return missing()
            body = json.loads(raw)
            parent = os.path.dirname(p)
            ref = body.get("parentReference", {}).get("id")
            if ref:
                parent = ref[3:]
            target = local("onedrive", parent.rstrip("/") + "/" + body.get("name", os.path.basename(f)))
            if os.path.exists(target) and target != f:
                return self.send(409, {"error": {"code": "nameAlreadyExists", "message": "exists"}})
            os.rename(f, target)
            return self.send(200, {"name": os.path.basename(target)})
        self.send(400, {"error": {"code": "invalidRequest", "message": "unsupported %s %s" % (method, rest)}})

    def graph_chunk(self, method, sid):
        raw = self.body()
        if method == "DELETE":
            s = sessions.pop(sid, None)
            if s:
                os.remove(s[0])
            return self.send(204)
        tmp, target, mtime = sessions[sid]
        if method == "GET":
            return self.send(200, {"nextExpectedRanges": ["%d-" % os.path.getsize(tmp)]})
        start, end_total = self.headers["Content-Range"][6:].split("-")
        end, total = end_total.split("/")
        if int(start) != os.path.getsize(tmp) or int(end) - int(start) + 1 != len(raw):
            return self.send(416, {"error": {"code": "invalidRange", "message": "bad range"}})
        with open(tmp, "ab") as h:
            h.write(raw)
        if int(start) > 0 and int(end) + 1 < int(total) and sid not in flaked:
            flaked.add(sid)
            return self.send(503, {"error": {"code": "serviceNotAvailable", "message": "try again"}}, headers={"Retry-After": "1"})
        if int(end) + 1 < int(total):
            return self.send(202, {"nextExpectedRanges": ["%d-" % (int(end) + 1)]})
        os.replace(tmp, target)
        if mtime:
            t = parse_iso(mtime)
            os.utime(target, (t, t))
        del sessions[sid]
        self.send(201, {"name": os.path.basename(target)})

    def download_link(self, did):
        if self.headers.get("Authorization"):
            return self.send(400, {"error": "download links must be fetched without a token"})
        f = downloads.get(did)
        if not f or not os.path.isfile(f):
            return self.send(404, {})
        with open(f, "rb") as h:
            self.send(200, raw=h.read())


if __name__ == "__main__":
    print("fake cloud on %d, files in %s" % (PORT, ROOT), flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
