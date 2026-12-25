
import zipfile, os
src = "/workspace/team-postit/src"
out = "/workspace/team-postit/AI_포스트잇_설치팩.zip"
p = os.path.join(src, "postit_server.ps1")
b = open(p, "rb").read().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
open(p, "wb").write(b)
if os.path.exists(out): os.remove(out)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, dirs, files in os.walk(src):
        for f in sorted(files):
            full = os.path.join(root, f)
            z.write(full, os.path.relpath(full, src))
z = zipfile.ZipFile(out)
print("testzip:", z.testzip())
for i in z.infolist():
    print(i.filename, i.file_size)
print("files", len(z.infolist()), "zip bytes", os.path.getsize(out))
b = open(p, "rb").read()
print("server CRLF", b.count(b"\r\n") == b.count(b"\n"), "BOM", b.startswith(b"\xef\xbb\xbf"))
