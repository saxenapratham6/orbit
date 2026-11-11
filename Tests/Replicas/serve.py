"""Local test server for the replica application forms.

Serves the forms, relays each page's messages to a debug Orbit bridge running on a throwaway
profile (ORBIT_JOBS_DIR), and answers the forms' lookup boxes (places, schools).
Never touches your real Orbit data and never calls an AI.
"""
import http.server, json, os, struct, subprocess, sys, tempfile, urllib.parse

EXE, ROOT = sys.argv[1], os.path.dirname(os.path.abspath(__file__))
CONTENT = os.path.join(ROOT, "..", "..", "Extension", "content.js")
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
tmp = tempfile.mkdtemp()
env = dict(os.environ, ORBIT_JOBS_DIR=tmp)
ORIGIN = "chrome-extension://ifkbmioehjhfbjbkcipnfjijkagcfade/"

def talk(m):
    p = subprocess.Popen([EXE, ORIGIN], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
    b = json.dumps(m).encode(); p.stdin.write(struct.pack("<I", len(b)) + b); p.stdin.flush()
    n = struct.unpack("<I", p.stdout.read(4))[0]; r = json.loads(p.stdout.read(n)); p.stdin.close(); p.wait(); return r

E = dict(school="", degree="", field="", gpa="", startDate="", endDate="", location="")
X = dict(company="", title="", location="", startDate="", endDate="", current=False, highlights=[])
profile = dict(firstName="Ada", lastName="Lovelace", email="ada@example.com", phone="555-010-2030", address="", city="Boston",
    state="Massachusetts", zip="02115", country="United States", linkedin="https://linkedin.com/in/ada", github="https://github.com/ada",
    website="", summary="", skills=["Swift"], certifications=[], awards=[], languages=[], projects=[],
    education=[dict(E, school="Northeastern University", degree="Bachelor of Science", field="Computer Science", gpa="3.8", startDate="2023-09", endDate="2027-05")],
    experience=[dict(X, company="Analytical Engines", title="Intern", startDate="2026-05", current=True)])
assert talk({"type": "_seed", "profile": profile}).get("ok")
# Answers "you" gave on earlier applications, worded differently from these forms on purpose.
talk({"type": "save", "items": [dict(question=q, answer=a, type="text") for q, a in [
    ("Are you legally authorized to work in the United States?", "Yes"),
    ("Will you now or in the future require visa sponsorship for employment?", "No"),
    ("Gender", "Man"), ("Are you Hispanic or Latino?", "No"), ("Veteran status", "Not a veteran"),
    ("Do you have a disability?", "No"), ("Are you 18 years of age or older?", "Yes"),
    ("When can you start?", "June 2027"), ("How did you hear about this job?", "LinkedIn"),
    ("Are you willing to relocate?", "Yes"),
    ("Are you authorized to work in the country where the job is located?", "Yes")]]})

PLACES = ["Boston, Massachusetts, United States", "Boston, Lincolnshire, United Kingdom", "Boston, Georgia, United States", "Austin, Texas, United States"]
SCHOOLS = ["Northeastern University", "Northeastern Illinois University", "Northwestern University", "Boston University"]
LOG = []

class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=ROOT, **k)
    def log_message(self, *a): pass
    def reply(self, body, ctype="application/json"):
        b = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(200); self.send_header("Content-Type", ctype); self.send_header("Cache-Control", "no-store"); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        u = urllib.parse.urlparse(self.path); q = urllib.parse.parse_qs(u.query).get("q", [""])[0].lower().replace(",", " ")
        words = q.split()
        match = lambda xs: [x for x in xs if words and all(w in x.lower().replace(",", " ").split() or any(t.startswith(w) for t in x.lower().replace(",", " ").split()) for w in words)]
        if u.path == "/content.js": return self.reply(open(CONTENT, "rb").read(), "text/javascript")
        if u.path == "/places": return self.reply(match(PLACES))
        if u.path == "/schools": return self.reply(match(SCHOOLS))
        if u.path == "/log": return self.reply(LOG)
        return super().do_GET()
    def do_POST(self):
        m = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if m.get("type") == "page": m.update(tabId=1, frameId=0)
        r = talk(m); LOG.append([m.get("type"), r if m.get("type") != "resume" else "…"])
        self.reply(r)

print(f"Replica forms: http://127.0.0.1:{PORT}/run.html", flush=True)
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
