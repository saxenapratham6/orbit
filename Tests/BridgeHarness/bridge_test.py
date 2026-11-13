"""Drives the native-messaging host over its real stdin/stdout protocol with a throwaway profile."""
import json, struct, subprocess, sys, tempfile, os

exe, origin = sys.argv[1], "chrome-extension://ifkbmioehjhfbjbkcipnfjijkagcfade/"
tmp = tempfile.mkdtemp()
env = dict(os.environ, ORBIT_JOBS_DIR=tmp)

def talk(msgs, org=origin):
    p = subprocess.Popen([exe, org], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
    out = []
    for m in msgs:
        b = json.dumps(m).encode()
        p.stdin.write(struct.pack("<I", len(b)) + b); p.stdin.flush()
        n = struct.unpack("<I", p.stdout.read(4))[0]
        out.append(json.loads(p.stdout.read(n)))
    p.stdin.close(); p.wait()
    return out

def check(label, ok):
    print("PASS" if ok else "FAIL", label)
    if not ok: sys.exit(1)

profile = dict(firstName="Ada", lastName="Lovelace", email="ada@example.com", phone="555-010-2030", address="", city="Boston",
    state="Massachusetts", zip="02115", country="United States", linkedin="https://linkedin.com/in/ada", github="https://github.com/ada",
    website="", summary="", skills=["Swift"], certifications=[], awards=[], languages=[], projects=[],
    education=[dict(school="Northeastern University", degree="Bachelor of Science", field="Computer Science", gpa="3.8", startDate="2023-09", endDate="2027-05", location="")],
    experience=[dict(company="Analytical Engines", title="Intern", location="", startDate="2026-05", endDate="", current=True, highlights=[])])

p = subprocess.run([exe, "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"], input=b"", capture_output=True, env=env)
check("unknown extension ID is refused", p.returncode == 1 and p.stdout == b"")

r = talk([{"type": "status", "rid": 7}])[0]
check("status before setup: no profile, rid echoed", r.get("hasProfile") is False and r.get("rid") == 7)
check("fill without a profile explains what to do", "resume" in talk([{"type": "fill", "fields": []}])[0].get("error", "").lower())
check("seed profile", talk([{"type": "_seed", "profile": profile}])[0].get("ok"))

raw = open(os.path.join(tmp, "jobs.bin"), "rb").read()
check("profile is encrypted on disk", b"Lovelace" not in raw and b"ada@example.com" not in raw)
check("resume file is encrypted on disk", b"%PDF" not in open(os.path.join(tmp, "resume.bin"), "rb").read())
check("files are mode 0600", all(oct(os.stat(os.path.join(tmp, f)).st_mode)[-3:] == "600" for f in ["jobs.bin", "resume.bin"]))

fields = [
    dict(id="f1", label="First Name *", type="text"), dict(id="f2", label="Email", type="email"),
    dict(id="f3", label="Country", type="select", options=["Canada", "United States of America"]),
    dict(id="f4", label="Resume/CV", type="file"), dict(id="f5", label="Cover letter", type="file"),
    dict(id="f6", label="Are you legally authorized to work in the United States?", type="radio", options=["Yes", "No"]),
    dict(id="f7", label="I agree to the privacy policy", type="checkbox"),
    dict(id="f8", label="Degree", type="select", options=["High School", "Bachelor's Degree", "Master's Degree"]),
    dict(id="f9", label="", type="text"),
]
a = {x["id"]: x for x in talk([{"type": "fill", "fields": fields, "job": {"url": "https://x.test/job"}}])[0]["answers"]}
check("first name from profile", a["f1"] == dict(id="f1", action="fill", value="Ada", source="profile"))
check("email from profile", a["f2"]["value"] == "ada@example.com")
check("country mapped to the form's option", a["f3"]["value"] == "United States of America")
check("resume upload offered", a["f4"]["action"] == "file")
check("cover-letter upload left alone", a["f5"]["action"] == "skip")
check("work authorization is asked, never guessed", a["f6"]["action"] == "ask")
check("consent checkbox left for you", a["f7"]["action"] == "skip")
check("degree mapped to option", a["f8"]["value"] == "Bachelor's Degree")
check("unlabeled field skipped", a["f9"]["action"] == "skip")

r = talk([{"type": "save", "items": [
    {"question": "Are you legally authorized to work in the United States?", "answer": "Yes", "type": "radio"},
    {"question": "First name", "answer": "Ada", "type": "text"},
    {"question": "Password", "answer": "hunter2", "type": "password"},
    {"question": "Social Security Number", "answer": "123-45-6789", "type": "text"}]}])[0]
check("only the real question is saved (not profile basics, passwords, SSN)", r.get("saved") == 1)
a = {x["id"]: x for x in talk([{"type": "fill", "fields": fields, "job": {}}])[0]["answers"]}
check("saved answer is reused next time", a["f6"] == dict(id="f6", action="fill", value="Yes", source="saved"))
check("status counts", talk([{"type": "status"}])[0].get("answers") == 1)

talk([{"type": "save", "items": [{"question": "Gender", "answer": "Male", "type": "select"},
    {"question": "Race", "answer": "Asian | White", "type": "checkbox"},
    {"question": "Will you require visa sponsorship?", "answer": "No", "type": "radio"}]}])
more = [
    dict(id="g1", label="I identify my gender as:", type="select", options=["Man", "Woman", "Non-binary", "I don't wish to answer"]),
    dict(id="g2", label="I identify my race/ethnicity as (please mark all that apply):", type="checkbox",
         options=["Asian (Not Hispanic or Latino)", "White (Not Hispanic or Latino)", "Black or African American"]),
    dict(id="g3", label="Do you now or in the future require immigration support or visa sponsorship to continue working in the United States?",
         type="select", options=["Yes, I will require sponsorship", "No, I do not require sponsorship"]),
    dict(id="g4", label="I identify my sexual orientation as:", type="select", options=["Heterosexual", "Gay or Lesbian"]),
    dict(id="g5", label="I identify my gender as:", type="select", options=["Agender", "Bigender"]),
]
a = {x["id"]: x for x in talk([{"type": "fill", "fields": more, "job": {}}])[0]["answers"]}
check('saved "Male" picks the form\'s "Man"', a["g1"].get("value") == "Man" and a["g1"]["source"] == "saved")
check("multi-select answers mapped to the form's wording", a["g2"].get("value") == "Asian (Not Hispanic or Latino) | White (Not Hispanic or Latino)")
check('saved "No" picks the full "No, I do not require sponsorship"', a["g3"].get("value") == "No, I do not require sponsorship")
check("a different topic is still asked, not guessed", a["g4"]["action"] == "ask")
check("no equivalent option: asked, not forced", a["g5"]["action"] == "ask")

talk([{"type": "applied", "job": {"url": "https://x.test/job", "company": "X", "title": "SWE"}}] * 2)
r = talk([{"type": "resume"}])[0]
check("resume returned to the extension", r.get("name") == "resume.pdf" and r.get("base64") == "JVBERi10ZXN0")
check("unknown message type rejected", "error" in talk([{"type": "vault"}])[0])
check("no message type can reach the vault", "error" in talk([{"type": "get", "name": "OPENAI_API_KEY"}])[0])
essay = "I built a retrieval pipeline that cut support response time by 40 percent. " * 6
r = talk([{"type": "save", "items": [{"question": "Why do you want to work at Acme?", "answer": essay, "type": "textarea"}]}])[0]
check("long written answer is kept", r.get("saved") == 1)
a = {x["id"]: x for x in talk([{"type": "fill", "job": {}, "fields": [dict(id="e1", label="Why do you want to work at Acme?", type="textarea")]}])[0]["answers"]}
check("...as writing material, not pasted back verbatim", a["e1"]["action"] != "fill" or a["e1"].get("value") != essay)

# --- Learning from your own edits, and undo ---
r = talk([{"type": "save", "items": [dict(question="Are you able to work from our San Francisco office three days per week?", answer="Yes", type="radio", corrected=True)]}])[0]
check("a button-group answer you clicked is learned", r.get("saved") == 1 and r["learned"][0]["kind"] == "answer")
r = talk([{"type": "save", "items": [dict(question="Are you able to work from our San Francisco office three days per week?", answer="No", type="radio", corrected=True)]}])[0]
check("changing it records the previous answer for undo", r["learned"][0].get("previous") == "Yes")
talk([{"type": "forget", "items": r["learned"]}])
a = talk([{"type": "fill", "fields": [dict(id="o1", label="Are you able to work from our San Francisco office three days per week?", type="radio", options=["Yes", "No"])]}])[0]["answers"][0]
check("undo restores the earlier answer", a.get("value") == "Yes" and a.get("source") == "saved")

r = talk([{"type": "save", "items": [dict(question="Phone", answer="555-999-0000", type="tel")]}])[0]
check("remembering a page never rewrites your profile", r.get("saved") == 0)
r = talk([{"type": "save", "items": [dict(question="Phone", answer="555-999-0000", type="tel", corrected=True)]}])[0]
check("a correction you typed updates the profile", r["learned"][0] == dict(kind="profile", key="phone", question="Phone", previous="555-010-2030"))
a = talk([{"type": "fill", "fields": [dict(id="p1", label="Phone", type="tel")]}])[0]["answers"][0]
check("...and is used next time", a.get("value") == "555-999-0000")
talk([{"type": "forget", "items": r["learned"]}])
a = talk([{"type": "fill", "fields": [dict(id="p1", label="Phone", type="tel")]}])[0]["answers"][0]
check("...and undo puts the old one back", a.get("value") == "555-010-2030")

r = talk([{"type": "save", "items": [dict(question="School", answer="MIT", type="text", section="education", corrected=True)]}])[0]
check("entries of an education block are not saved as answers", r.get("saved") == 0)

# --- Search-as-you-type dropdowns and repeated blocks ---
r = talk([{"type": "match", "value": "Bachelor of Science", "options": ["Associate's Degree", "Bachelor's Degree", "Master's Degree"]}])[0]
check("match maps your answer onto search results", r.get("option") == "Bachelor's Degree")
check("match returns nothing when nothing fits", "option" not in talk([{"type": "match", "value": "PhD", "options": ["Bachelor's Degree"]}])[0])
fields = [
    dict(id="s1", label="School", type="text", section="education", index=0),
    dict(id="s2", label="School", type="text", section="education", index=1),
    dict(id="s3", label="Start date month", type="select", options=["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"], section="education", index=0),
    dict(id="s4", label="Start date year", type="text", section="education", index=0),
    dict(id="s5", label="Where are you currently located?", type="text"),
]
a = {x["id"]: x for x in talk([{"type": "fill", "fields": fields}])[0]["answers"]}
check("first education block gets your school", a["s1"].get("value") == "Northeastern University")
check("an extra education block is left empty, not guessed", a["s2"]["action"] == "skip")
check("split start month", a["s3"].get("value") == "September")
check("split start year", a["s4"].get("value") == "2023")
check("'Where are you currently located?' from profile", a["s5"].get("value") == "Boston, Massachusetts")

# --- Job page prompt (Phase 4) ---
site = "orbit-test-%d.example" % os.getpid()
url = "https://%s/jobs/1" % site
r = talk([{"type": "page", "state": "ready", "url": url, "company": "acme", "title": "Engineer", "fields": 12, "tabId": 41, "frameId": 0}])[0]
check("job page reported: the page should ask", r.get("ask") is True)
pg = json.load(open(os.path.join(tmp, "jobpage.json")))
check("widget sees the open application", pg["url"] == url and pg["state"] == "ready" and pg["tabId"] == 41)
check("only the address, company and title are kept", set(pg) <= {"url", "company", "title", "fields", "state", "tabId", "frameId", "browser", "time"})
talk([{"type": "quiet", "site": site, "on": True}])
r = talk([{"type": "page", "state": "ready", "url": url, "tabId": 41}])[0]
check("silenced site: the page doesn't ask", r.get("ask") is False)
talk([{"type": "quiet", "site": site, "on": False}])
check("un-silenced site asks again", talk([{"type": "page", "state": "ready", "url": url, "tabId": 41}])[0].get("ask") is True)
talk([{"type": "page", "state": "gone", "url": "https://other.example/x", "tabId": 99}])
check("another tab closing doesn't clear it", json.load(open(os.path.join(tmp, "jobpage.json")))["state"] == "ready")
talk([{"type": "page", "state": "gone", "url": url, "tabId": 41}])
check("closing the tab clears it", json.load(open(os.path.join(tmp, "jobpage.json")))["state"] == "gone")
check("non-web pages are refused", "error" in talk([{"type": "page", "url": "file:///etc/passwd"}])[0])

# The widget's Autofill button reaches the page over the kept-open connection.
import time
p = subprocess.Popen([exe, origin], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
def write(m):
    b = json.dumps(m).encode(); p.stdin.write(struct.pack("<I", len(b)) + b); p.stdin.flush()
def read():
    n = struct.unpack("<I", p.stdout.read(4))[0]; return json.loads(p.stdout.read(n))
write({"type": "listen"}); check("listen acknowledged", read().get("ok") is True)
req = os.path.join(tmp, "autofill-request.json")
json.dump({"tabId": 41, "frameId": 2, "url": url, "time": time.time() - 60}, open(req + ".tmp", "w")); os.rename(req + ".tmp", req)
time.sleep(1.2)
check("a stale request is dropped, not acted on", not os.path.exists(req))
json.dump({"tabId": 41, "frameId": 2, "url": url, "time": time.time()}, open(req + ".tmp", "w")); os.rename(req + ".tmp", req)
m = read()
check("the widget's request reaches the extension", m.get("type") == "autofill" and m.get("tabId") == 41 and m.get("frameId") == 2)
check("...exactly once", not os.path.exists(req))
p.stdin.close(); p.wait(timeout=5)

# --- Measuring (Phase 5) ---
u = "https://jobs.example/apply/7"
check("fill counts recorded", talk([{"type": "stats", "url": u, "company": "acme", "title": "Eng", "total": 20, "filled": 16, "drafts": 2, "asked": 4}])[0].get("ok"))
talk([{"type": "stats", "url": u, "total": 20, "filled": 17, "asked": 3, "learned": 3}])
check("stats aren't readable in plain text on disk", b"jobs.example" not in open(os.path.join(tmp, "jobs.bin"), "rb").read())
r = talk([{"type": "report", "url": u, "title": "Eng", "fields": [dict(label="Where are you located?", orbit="asked")], "picked": None, "formHtml": "<form></form>"}])[0]
check("miss report saved", r.get("ok") and r["file"].startswith("jobs.example "))
rep = json.load(open(os.path.join(tmp, "Miss Reports", r["file"])))
check("report has the layout and a timestamp", rep["fields"][0]["label"] == "Where are you located?" and "savedAt" in rep and "type" not in rep)
check("report folder is private", oct(os.stat(os.path.join(tmp, "Miss Reports")).st_mode)[-3:] == "700")
check("report for a non-web page refused", "error" in talk([{"type": "report", "url": "javascript:alert(1)"}])[0])
check("stats for a non-web page refused", "error" in talk([{"type": "stats", "url": "file:///x"}])[0])

# --- Two-step fill: known answers first, AI after ---
fields = [dict(id="k1", label="First Name", type="text"), dict(id="k2", label="Why do you want to work here?", type="textarea")]
a = {x["id"]: x for x in talk([{"type": "fill", "fields": fields, "stage": "rules"}])[0]["answers"]}
check("rules step fills what's known at once", a["k1"].get("value") == "Ada")
check("...and marks the rest as waiting for the AI", a["k2"]["action"] == "pending")
a = {x["id"]: x for x in talk([{"type": "fill", "fields": fields[1:], "stage": "ai"}])[0]["answers"]}
check("AI step answers (or asks) the rest", a["k2"]["action"] in ("ask", "fill"))
print("ALL BRIDGE TESTS PASSED")
