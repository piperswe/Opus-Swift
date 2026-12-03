"""Compile a client that takes the address of every release header function."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

reference, native = map(Path, sys.argv[1:])
include = reference / "include"
headers = sorted(include.glob("opus*.h"))
packaged = Path(__file__).resolve().parents[2] / "Native/Sources/OpusC/include"
if [h.name for h in headers] != [h.name for h in sorted(packaged.glob("*.h"))]:
    sys.exit("OpusC header inventory differs from Opus 1.5.2")
for header in headers:
    if header.read_bytes() != (packaged / header.name).read_bytes():
        sys.exit(f"OpusC header differs from Opus 1.5.2: {header.name}")
source = "".join(f'#include "{h.name}"\n' for h in headers)
cc = ["clang", "-std=c11", "-DCUSTOM_MODES", "-I", str(include)]
tree = json.loads(subprocess.check_output(
    [*cc, "-Xclang", "-ast-dump=json", "-fsyntax-only", "-x", "c", "-"],
    input=source.encode()
))
names = sorted({decl["name"] for decl in tree["inner"] if decl["kind"] == "FunctionDecl"
                and decl["name"].startswith("opus_") and decl.get("storageClass") != "static"})
if not names:
    sys.exit("No public declarations found")
# Relocations in this volatile array require the linker to resolve every symbol.
source += '#include <stdio.h>\ntypedef void (*function)(void);\n'
source += 'static function volatile exports[] = {\n'
source += ''.join(f'    (function){name},\n' for name in names)
source += '''};
int main(void) {
    for (size_t i=0; i<sizeof(exports)/sizeof(exports[0]); i++)
        if (!exports[i]) return 1;
    return puts(opus_get_version_string()) < 0;
}
'''
with tempfile.TemporaryDirectory() as tmp:
    client = Path(tmp) / "exports.c"
    client.write_text(source)
    versions = []
    for links in [[str(reference / ".libs/libopus.a"), "-lm"],
                  [f"-L{native}", "-lOpusC", f"-Wl,-rpath,{native}"]]:
        exe = Path(tmp) / "client"
        subprocess.run([*cc, str(client), *links, "-o", str(exe)], check=True)
        versions.append(subprocess.check_output([exe]).decode().strip())
    if versions[0] != versions[1]:
        sys.exit(f"Version strings differ: {versions}")
    print(f"{len(names)} public functions linked against both libraries ({versions[0]})")
