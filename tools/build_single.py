#!/usr/bin/env python3
"""Rebuild tu102_fuse_dump.sh from tu102_fuse_read.c + analyze.py (keeps them byte-identical)."""
import os
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
head = open("tools/head.sh").read(); tail = open("tools/tail.sh").read()
c = open("tu102_fuse_read.c").read(); py = open("analyze.py").read()
assert "EOF_C" not in c and "EOF_PY" not in py
mid = ("cat > \"$WORK/tu102_fuse_read.c\" <<'EOF_C'\n" + c + "EOF_C\n"
       "cat > \"$WORK/analyze.py\" <<'EOF_PY'\n" + py + "EOF_PY\n")
open("tu102_fuse_dump.sh", "w").write(head + mid + tail)
os.chmod("tu102_fuse_dump.sh", 0o755)
print("tu102_fuse_dump.sh rebuilt")
