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

talk([{"type": "applied", "job": {"url": "https://x.test/job", "company": "X", "title": "SWE"}}] * 2)
r = talk([{"type": "resume"}])[0]
check("resume returned to the extension", r.get("name") == "resume.pdf" and r.get("base64") == "JVBERi10ZXN0")
check("unknown message type rejected", "error" in talk([{"type": "vault"}])[0])
check("no message type can reach the vault", "error" in talk([{"type": "get", "name": "OPENAI_API_KEY"}])[0])
print("ALL BRIDGE TESTS PASSED")
