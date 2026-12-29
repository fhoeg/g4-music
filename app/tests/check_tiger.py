#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Static checker for Mac OS X 10.4 Tiger / Objective-C 1.0 compatibility.

Checks all top-level *.h and *.m files in the given app directory:
1. Pure ASCII only (no byte >= 0x80).
2. Forbidden Objective-C 2.0+ features:
   @property, @synthesize, @dynamic, @autoreleasepool, @optional, @required,
   @try/@catch/@finally/@throw/@synchronized, fast enumeration `for (... in ...)`,
   blocks (`^{`, `^(`), modern literals (`@[`, `@{`, `@(`, `@YES`, `@NO`, `@1`).
3. Instance variables in `@interface ... { ... }` must start with `_`.
4. Every Objective-C selector piece, Cocoa/CF/QT/CoreServices symbol, C function
   call, and superclass/protocol name must exist in `app/tests/tiger-words.local.txt`
   (if generated locally by `g4build.sh probe`) or `app/tests/tiger-words.txt`
   (or be declared locally in `app/`, or in the small C99 stdlib allowlist).

Pass `--self-test` to verify deliberate injections (including
`stringByReplacingOccurrencesOfString:` and `@property`) are caught.
"""

import argparse
import glob
import os
import re
import shutil
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_APP_DIR = os.path.dirname(HERE)
LOCAL_WORDS_FILE = os.path.join(HERE, "tiger-words.local.txt")
DEFAULT_WORDS_FILE = (
    LOCAL_WORDS_FILE if os.path.isfile(LOCAL_WORDS_FILE)
    else os.path.join(HERE, "tiger-words.txt")
)

C_STDLIB_WORDS = {
    # C keywords / control / operators
    "if", "else", "for", "while", "do", "switch", "case", "default",
    "break", "continue", "return", "goto", "sizeof", "typedef", "struct",
    "union", "enum", "static", "extern", "const", "volatile", "register",
    "auto", "inline", "void", "char", "short", "int", "long", "float",
    "double", "signed", "unsigned", "BOOL", "YES", "NO", "nil", "Nil",
    "NULL", "self", "super", "id", "SEL", "IMP", "Class", "Protocol",
    "defined", "main",
    # C standard library / POSIX functions & types used in app/
    "va_list", "va_start", "va_end", "va_arg", "fabs", "floor", "ceil",
    "strlen", "strcmp", "strncmp", "memcpy", "memset", "snprintf", "calloc", "free",
    "printf", "fprintf", "puts", "size_t", "ssize_t",
    # Compat.h guards & types
    "NSINTEGER_DEFINED", "CGFLOAT_DEFINED", "NSInteger", "NSUInteger",
    "CGFloat", "G4_TESTING", "G4_FAKE_PICTURE_VIEW", "__LP64__",
    # Obj-C directives / special keywords
    "selector", "encode", "protocol", "class", "interface", "implementation",
    "end", "public", "private", "protected", "defs", "compatibility_alias",
    "bycopy",
}

# Exception list strictly limited to Tiger 10.4 QuickTime / Carbon / POSIX
# symbols verified on Tiger 10.4 outside the framework headers scanned by
# `g4build.sh probe`.
MPIN_TIGER_WORDS = {
    # QuickTime ImageCompression / QuickDraw (qt path in mpin.m)
    "ImageSequence", "CDSequenceEnd", "NewHandleClear", "Long2Fix",
    "SetIdentityMatrix", "ScaleMatrix", "FloatToFixed", "TranslateMatrix",
    "DecompressSequenceBeginS", "srcCopy", "bestSpeedCodec", "GetPortBounds",
    "CodecFlags", "SetPort", "DecompressSequenceFrameWhen", "QDFlushPortBuffer",
    # Carbon full-screen UI mode (mpin.m)
    "SetSystemUIMode", "kUIModeAllHidden", "kUIModeNormal",
    # POSIX shared memory / signal / pipe control (mpin.m + safe stdin write)
    "shm_open", "shm_unlink", "mmap", "munmap", "MAP_SHARED", "PROT_READ",
    "MAP_FAILED", "O_RDONLY", "signal", "SIGPIPE", "SIG_IGN", "SIGKILL",
    "kill", "getpid", "close", "errno", "strerror", "write",
    # Mach host CPU load statistics (mpin.m)
    "host_statistics", "mach_host_self", "HOST_CPU_LOAD_INFO",
    "HOST_CPU_LOAD_INFO_COUNT", "host_cpu_load_info_data_t",
    "mach_msg_type_number_t", "host_info_t", "CPU_STATE_MAX", "CPU_STATE_IDLE",
}

FORBIDDEN_PATTERNS = [
    ("@property", re.compile(r"@property\b")),
    ("@synthesize", re.compile(r"@synthesize\b")),
    ("@dynamic", re.compile(r"@dynamic\b")),
    ("@autoreleasepool", re.compile(r"@autoreleasepool\b")),
    ("@optional", re.compile(r"@optional\b")),
    ("@required", re.compile(r"@required\b")),
    ("@try/@catch/@synchronized (needs -fobjc-exceptions)",
     re.compile(r"@(?:try|catch|finally|throw|synchronized)\b")),
    ("fast enumeration `for (... in ...)`",
     re.compile(r"\bfor\s*\([^;{}()]*\bin\b[^;{}()]*\)")),
    ("block literal",
     re.compile(r"\^\s*(?:\(|\{|[A-Za-z_][A-Za-z0-9_*\s]*\()")),
    ("modern Objective-C literal (@[/@{/@(/@YES/@NO/@num)",
     re.compile(r"@(?:\[|\{|\(|YES\b|NO\b|-?[0-9])")),
]

COCOA_SYMBOL_RE = re.compile(
    r"\b(?:NS|CF|CG|QT|CA|CI|UI|kCF|kCG|kQT|kAudio|OS)[A-Za-z0-9_]+\b"
)


def strip_comments_and_strings(src):
    """Replace comments and string/char literals with spaces, preserving newlines."""
    out = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        nxt = src[i + 1] if i + 1 < n else ""
        # Line comment
        if ch == "/" and nxt == "/":
            out.append("  ")
            i += 2
            while i < n and src[i] != "\n":
                out.append(" ")
                i += 1
            continue
        # Block comment
        if ch == "/" and nxt == "*":
            out.append("  ")
            i += 2
            while i < n - 1 and not (src[i] == "*" and src[i + 1] == "/"):
                out.append("\n" if src[i] == "\n" else " ")
                i += 1
            if i < n - 1:
                out.append("  ")
                i += 2
            continue
        # Obj-C @"..." or C "..." string literal
        if (ch == "@" and nxt == '"') or ch == '"':
            if ch == "@":
                out.append("  ")
                i += 2
            else:
                out.append(" ")
                i += 1
            while i < n and src[i] != '"':
                if src[i] == "\\" and i + 1 < n:
                    out.append("  ")
                    i += 2
                else:
                    out.append("\n" if src[i] == "\n" else " ")
                    i += 1
            if i < n:
                out.append(" ")
                i += 1
            continue
        # Char literal
        if ch == "'":
            out.append(" ")
            i += 1
            while i < n and src[i] != "'":
                if src[i] == "\\" and i + 1 < n:
                    out.append("  ")
                    i += 2
                else:
                    out.append(" ")
                    i += 1
            if i < n:
                out.append(" ")
                i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def line_no_at(text, pos):
    return text.count("\n", 0, pos) + 1


def collect_local_definitions(cleaned_files):
    """Collect symbols defined by the app itself (classes, methods, C funcs, enums, macros)."""
    local = set()
    for _fname, code in cleaned_files.items():
        # Classes / protocols / categories
        for m in re.finditer(r"@(?:interface|implementation|protocol)\s+([A-Za-z_][A-Za-z0-9_]*)", code):
            local.add(m.group(1))
        # Preprocessor macros
        for m in re.finditer(r"^\s*#\s*define\s+([A-Za-z_][A-Za-z0-9_]*)", code, re.MULTILINE):
            local.add(m.group(1))
        # Method declarations / definitions: lines starting with - or + (may span lines)
        for m in re.finditer(r"^\s*[-+]\s*\([^)]+\)([^;{]+)", code, re.MULTILINE):
            sig = m.group(1)
            if ":" in sig:
                for kw in re.finditer(r"([A-Za-z_][A-Za-z0-9_]*)\s*:", sig):
                    local.add(kw.group(1))
            else:
                um = re.match(r"\s*([A-Za-z_][A-Za-z0-9_]*)", sig)
                if um:
                    local.add(um.group(1))
        # Typedefs / enums / structs / C functions
        for m in re.finditer(r"\btypedef\b[^;]+?\b([A-Za-z_][A-Za-z0-9_]*)\s*;", code, re.DOTALL):
            local.add(m.group(1))
        for m in re.finditer(r"\b(?:enum|struct|union)\s*(?:[A-Za-z_][A-Za-z0-9_]*)?\s*\{([^}]*)\}", code, re.DOTALL):
            body = m.group(1)
            for em in re.finditer(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*(?:=|,|$)", body):
                local.add(em.group(1))
        # Top-level C function definitions/declarations (G4...)
        for m in re.finditer(r"^\s*(?:static\s+)?[A-Za-z_][A-Za-z0-9_*\s]*?\b(G4[A-Za-z0-9_]*)\s*\(", code, re.MULTILINE):
            local.add(m.group(1))
    return local


def check_ivars(fname, code, errors):
    """Verify every ivar in @interface ... { ... } starts with `_`."""
    pat = re.compile(
        r"@interface\s+[A-Za-z_][A-Za-z0-9_]*\s*(?::\s*[A-Za-z_][A-Za-z0-9_]*)?\s*\{([^}]*)\}",
        re.DOTALL,
    )
    for m in pat.finditer(code):
        block = m.group(1)
        base_line = line_no_at(code, m.start(1))
        for raw_stmt in block.split(";"):
            stmt = raw_stmt.strip()
            if not stmt or stmt.startswith("@"):
                continue
            # Strip array brackets if any
            stmt = re.sub(r"\[[^\]]*\]", "", stmt).strip()
            nm = re.search(r"([A-Za-z_][A-Za-z0-9_]*)\s*$", stmt)
            if nm:
                ivar = nm.group(1)
                if not ivar.startswith("_"):
                    errors.append(
                        "%s:%d: ivar '%s' must start with '_'" % (fname, base_line, ivar)
                    )


def extract_objc_selectors(code):
    """Extract (selector_keyword, pos) from Objective-C message sends and @selector(...)."""
    found = []

    # 1. @selector(a:b:) or @selector(foo)
    for m in re.finditer(r"@selector\s*\(([^)]+)\)", code):
        inner = m.group(1)
        pos = m.start(1)
        for piece in re.finditer(r"[A-Za-z_][A-Za-z0-9_]*", inner):
            found.append((piece.group(0), pos + piece.start()))

    # 2. Message sends [...] using bracket matching
    stack = []
    for idx, ch in enumerate(code):
        if ch == "[":
            stack.append(idx)
        elif ch == "]" and stack:
            start = stack.pop()
            inner = code[start + 1:idx]
            # Replace nested [...] and (...) with spaces so we inspect only this send
            flat = _blank_nested(inner)
            if ":" in flat:
                # Ignore ternary `a ? b : c` by only matching `word:` NOT preceded by `?`
                # and checking that there is a receiver before the first selector keyword.
                if "?" not in flat:
                    for km in re.finditer(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*:", flat):
                        found.append((km.group(1), start + 1 + km.start(1)))
            else:
                # Unary message: `[receiver selector]` -> two tokens (not array index `[i]`)
                um = re.match(r"^\s*\S+.*\s+([A-Za-z_][A-Za-z0-9_]*)\s*$", flat, re.DOTALL)
                if um:
                    sel = um.group(1)
                    if sel not in C_STDLIB_WORDS:
                        found.append((sel, start + 1 + um.start(1)))
    return found


def _blank_nested(s):
    out = []
    depth_br = 0
    depth_par = 0
    for ch in s:
        if ch == "[":
            depth_br += 1
            out.append(" ")
        elif ch == "]":
            if depth_br > 0:
                depth_br -= 1
            out.append(" ")
        elif ch == "(":
            depth_par += 1
            out.append(" ")
        elif ch == ")":
            if depth_par > 0:
                depth_par -= 1
            out.append(" ")
        elif depth_br > 0 or depth_par > 0:
            out.append(" ")
        else:
            out.append(ch)
    return "".join(out)


def check_directory(app_dir, words_file=DEFAULT_WORDS_FILE, extra_dirs=None,
                    allow_mpin=False):
    """Return list of error strings (empty list means PASS)."""
    errors = []
    if not os.path.isfile(words_file):
        return ["missing Tiger word list: %s" % words_file]
    with open(words_file, "r", encoding="utf-8") as fh:
        tiger_words = set(line.strip() for line in fh if line.strip())

    paths = sorted(
        glob.glob(os.path.join(app_dir, "*.h"))
        + glob.glob(os.path.join(app_dir, "*.m"))
    )
    if not paths:
        return ["no .h or .m files found in %s" % app_dir]

    cleaned_files = {}
    for path in paths:
        fname = os.path.basename(path)
        with open(path, "rb") as fh:
            raw = fh.read()
        # 1. Pure ASCII check
        for offset, b in enumerate(raw):
            if b >= 128:
                ln = raw[:offset].count(b"\n") + 1
                errors.append("%s:%d: non-ASCII byte 0x%02x" % (fname, ln, b))
                break
        text = raw.decode("ascii", errors="replace")
        cleaned = strip_comments_and_strings(text)
        cleaned_files[fname] = cleaned

        # 2. Forbidden Objective-C 2.0+ constructs
        for desc, pat in FORBIDDEN_PATTERNS:
            for m in pat.finditer(cleaned):
                errors.append(
                    "%s:%d: forbidden feature: %s"
                    % (fname, line_no_at(cleaned, m.start()), desc)
                )

        # 3. Ivars must start with `_`
        check_ivars(fname, cleaned, errors)

    # 4. Tiger word list check
    extra_cleaned = dict(cleaned_files)
    for edir in (extra_dirs or ()):
        for path in sorted(glob.glob(os.path.join(edir, "*.h"))):
            with open(path, "rb") as fh:
                raw = fh.read()
            text = raw.decode("ascii", errors="replace")
            extra_cleaned["extra:" + os.path.basename(path)] = strip_comments_and_strings(text)

    local_defs = collect_local_definitions(extra_cleaned)
    allowed = tiger_words | local_defs | C_STDLIB_WORDS
    if allow_mpin:
        allowed = allowed | MPIN_TIGER_WORDS

    for fname, cleaned in cleaned_files.items():
        # Strip preprocessor #include/#import lines before symbol extraction
        code_no_inc = re.sub(
            r"^\s*#\s*(?:import|include)\b[^\n]*",
            lambda m: " " * len(m.group(0)),
            cleaned,
            flags=re.MULTILINE,
        )

        # (a) All Cocoa/CoreFoundation/QTKit/Carbon-style symbols
        for m in COCOA_SYMBOL_RE.finditer(code_no_inc):
            sym = m.group(0)
            if sym not in allowed:
                errors.append(
                    "%s:%d: symbol '%s' not in tiger-words.txt"
                    % (fname, line_no_at(code_no_inc, m.start()), sym)
                )

        # (b) All Objective-C message selectors & @selector(...)
        for sel, pos in extract_objc_selectors(code_no_inc):
            if sel not in allowed:
                errors.append(
                    "%s:%d: selector '%s' not in tiger-words.txt"
                    % (fname, line_no_at(code_no_inc, pos), sel)
                )

        # (c) Superclass names in @interface Foo : Bar
        for m in re.finditer(r"@interface\s+[A-Za-z_][A-Za-z0-9_]*\s*:\s*([A-Za-z_][A-Za-z0-9_]*)", code_no_inc):
            sup = m.group(1)
            if sup not in allowed:
                errors.append(
                    "%s:%d: superclass '%s' not in tiger-words.txt"
                    % (fname, line_no_at(code_no_inc, m.start(1)), sup)
                )

        # (d) C function calls (excluding preprocessor directives and method decls)
        code_no_pp = re.sub(
            r"^\s*#[^\n]*",
            lambda m: " " * len(m.group(0)),
            code_no_inc,
            flags=re.MULTILINE,
        )
        for m in re.finditer(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*\(", code_no_pp):
            fn = m.group(1)
            # Skip Obj-C type casts / method return types like `- (void)foo` or `(__bridge ...)`
            before = code_no_pp[max(0, m.start() - 2):m.start()]
            if before.endswith("@"):
                continue
            if fn in allowed:
                continue
            errors.append(
                "%s:%d: function/symbol '%s' not in tiger-words.txt"
                % (fname, line_no_at(code_no_pp, m.start()), fn)
            )

    return errors


def run_self_test(app_dir, words_file):
    """Verify deliberate Tiger/Obj-C 2.0 violations in a copy are caught."""
    cases = [
        ("stringByReplacingOccurrencesOfString:",
         '\nstatic void _t1(NSString *s){ [s stringByReplacingOccurrencesOfString:@"a" withString:@"b"]; }\n'),
        ("@property",
         '\n@interface _BadProp : NSObject {} @property (retain) NSString *x; @end\n'),
        ("for (... in ...)",
         '\nstatic void _t2(NSArray *a){ for (id x in a) { (void)x; } }\n'),
        ("numberWithInteger:",
         '\nstatic void _t3(void){ [NSNumber numberWithInteger:1]; }\n'),
        ("NSOperation",
         '\nstatic void _t4(void){ NSOperation *op = nil; (void)op; }\n'),
        ("non-ASCII",
         '\n/* \xc3\xa4 */\n'),
    ]
    for label, snippet in cases:
        tmp = tempfile.mkdtemp(prefix="g4tigercheck.")
        try:
            for path in glob.glob(os.path.join(app_dir, "*.[hm]")):
                shutil.copy2(path, os.path.join(tmp, os.path.basename(path)))
            target = os.path.join(tmp, "Api.m")
            with open(target, "ab") as fh:
                fh.write(snippet.encode("latin-1"))
            errs = check_directory(tmp, words_file=words_file)
            if not errs:
                print("FAIL self-test: failed to catch %s" % label, file=sys.stderr)
                return False
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    return True


def main(argv=None):
    p = argparse.ArgumentParser(description="Check app/ for Tiger 10.4 compatibility.")
    p.add_argument("app_dir", nargs="?", default=DEFAULT_APP_DIR)
    p.add_argument("--words", default=DEFAULT_WORDS_FILE)
    p.add_argument("--extra-dir", action="append", default=[])
    p.add_argument("--allow-mpin", action="store_true")
    p.add_argument("--self-test", action="store_true")
    args = p.parse_args(argv)

    errors = check_directory(
        args.app_dir, words_file=args.words, extra_dirs=args.extra_dir,
        allow_mpin=args.allow_mpin)
    if errors:
        for e in errors:
            print("TIGER CHECK FAIL: %s" % e, file=sys.stderr)
        return 1

    if args.self_test:
        if not run_self_test(args.app_dir, args.words):
            return 1
        print("check_tiger: OK (app clean + 6 negative injections caught)")
    else:
        print("check_tiger: OK (%s)" % args.app_dir)
    return 0


if __name__ == "__main__":
    sys.exit(main())
