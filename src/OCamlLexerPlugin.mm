// OCamlLexerPlugin.mm — the plugin half of the OCaml Lexer, macOS port.
// Original: Apache-2.0, Zaneham (https://github.com/Zaneham).
//
// The lexer itself (ocaml_ilexer.cpp) is registered by the HOST: Nextpad++
// 1.1.5's NppExternalLexerManager probes the Lexilla exports and reads
// plugins/Config/OCamlLexer.xml (shipped in the install zip's top-level
// Config/ entry). This half adds olint integration: run `olint -f json` on
// open/save (or the "Lint now" command), draw severity squiggles, and show
// the diagnostic under the mouse as a calltip. olint is OPTIONAL: an olint
// binary next to the dylib wins, then $PATH; without one the lexer still
// works and linting is silently off (upstream behavior).
//
// Mac adaptations (fleet rules):
//  * Squiggle indicators come from NPPM_ALLOCATEINDICATOR (3), falling back
//    to upstream's fixed 20/21/22 only when allocation is unavailable.
//  * Mouse dwell is shared: tighten-only to 400 ms, never raise/reset; the
//    calltip is cancelled on DWELLEND only when WE showed it.
//  * Indicators are (re)configured per editor at apply time (per-tab views).
//  * "Is this buffer OCaml?" goes through NPPM_GETCURRENTLANGTYPE +
//    NPPM_GETLANGUAGENAME (host-level truth) instead of SCI_GETLEXERLANGUAGE.
//  * CreateProcess pipe capture → NSTask with a 5 s watchdog.

#include "NppPluginInterfaceMac.h"
#include "Scintilla.h"
#import <Cocoa/Cocoa.h>

#include <dlfcn.h>
#include <sys/stat.h>
#include <cstdio>
#include <cstring>
#include <string>

static const char *PLUGIN_NAME = "OCaml Lexer";

NppData g_nppData;
static FuncItem g_funcItems[1];

static int IND_ERR = 20, IND_WARN = 21, IND_INFO = 22;   // replaced by allocation
static bool g_indAllocated = false;
static bool g_tipShown = false;

static intptr_t Npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return g_nppData._sendMessage(g_nppData._nppHandle, msg, w, l);
}
static NppHandle CurrentSci() {
    int which = -1;
    Npp(NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    return (which == 1) ? g_nppData._scintillaSecondHandle : g_nppData._scintillaMainHandle;
}
static intptr_t Sci(NppHandle h, uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return g_nppData._sendMessage(h, msg, w, l);
}

static bool CurrentIsOCaml() {
    int lang = -1;
    Npp(NPPM_GETCURRENTLANGTYPE, 0, (intptr_t)&lang);
    if (lang < 95)   // L_EXTERNAL base
        return false;
    char name[64] = {0};
    Npp(NPPM_GETLANGUAGENAME, (uintptr_t)lang, (intptr_t)name);
    return strcasecmp(name, "OCaml") == 0;
}

/* ---- olint diagnostics (parsing is upstream code, pure C) ---- */

typedef struct {
    int  line, col, eline, ecol;
    int  startPos, endPos;
    char sev;
    char msg[320];
} Diag;

#define MAX_DIAGS 512
static Diag g_diags[MAX_DIAGS];
static int  g_nDiags = 0;

static bool objInt(const char *s, int len, const char *key, int *out) {
    int kl = (int)strlen(key);
    for (int i = 0; i + kl + 3 < len; i++) {
        if (s[i] == '"' && strncmp(s + i + 1, key, (size_t)kl) == 0 &&
            s[i + 1 + kl] == '"' && s[i + 2 + kl] == ':') {
            int j = i + 3 + kl; while (j < len && s[j] == ' ') j++;
            int sign = 1; if (j < len && s[j] == '-') { sign = -1; j++; }
            int v = 0; bool any = false;
            while (j < len && s[j] >= '0' && s[j] <= '9') { v = v * 10 + (s[j] - '0'); j++; any = true; }
            if (any) { *out = v * sign; return true; }
        }
    }
    return false;
}

static bool objStr(const char *s, int len, const char *key, char *out, int cap) {
    int kl = (int)strlen(key);
    for (int i = 0; i + kl + 3 < len; i++) {
        if (s[i] == '"' && strncmp(s + i + 1, key, (size_t)kl) == 0 &&
            s[i + 1 + kl] == '"' && s[i + 2 + kl] == ':') {
            int j = i + 3 + kl; while (j < len && s[j] == ' ') j++;
            if (j >= len || s[j] != '"') return false;
            j++; int o = 0;
            while (j < len && s[j] != '"' && o < cap - 1) {
                if (s[j] == '\\' && j + 1 < len) {
                    char c = s[j + 1];
                    out[o++] = (c == 'n') ? '\n' : (c == 't') ? '\t' : c; j += 2;
                } else out[o++] = s[j++];
            }
            out[o] = '\0'; return true;
        }
    }
    return false;
}

static void parseDiagnostics(const char *json, int n) {
    g_nDiags = 0;
    bool inStr = false; int depth = 0, objStart = -1;
    for (int i = 0; i < n; i++) {
        char c = json[i];
        if (inStr) { if (c == '\\') i++; else if (c == '"') inStr = false; continue; }
        if (c == '"') { inStr = true; continue; }
        if (c == '{') { if (depth == 0) objStart = i; depth++; }
        else if (c == '}') {
            depth--;
            if (depth == 0 && objStart >= 0 && g_nDiags < MAX_DIAGS) {
                const char *s = json + objStart; int len = i - objStart + 1;
                Diag *d = &g_diags[g_nDiags]; memset(d, 0, sizeof(*d));
                int v;
                if (objInt(s, len, "line", &v)) d->line = v;
                if (objInt(s, len, "col",  &v)) d->col  = v;
                d->eline = d->line; d->ecol = d->col + 1;
                if (objInt(s, len, "endline", &v)) d->eline = v;
                if (objInt(s, len, "endcol",  &v)) d->ecol  = v;
                char sevb[8] = ""; objStr(s, len, "severity", sevb, sizeof(sevb));
                d->sev = sevb[0] ? sevb[0] : 'W';
                char rule[16] = "", msg[256] = "", hint[200] = "";
                objStr(s, len, "rule", rule, sizeof(rule));
                objStr(s, len, "message", msg, sizeof(msg));
                bool hasHint = objStr(s, len, "hint", hint, sizeof(hint));
                snprintf(d->msg, sizeof(d->msg), "[%s] %s%s%s",
                         rule, msg, hasHint ? "\n  hint: " : "", hasHint ? hint : "");
                g_nDiags++;
            }
            objStart = -1;
        }
    }
}

static void allocateIndicators() {
    if (g_indAllocated)
        return;
    int start = -1;
    if (Npp(NPPM_ALLOCATEINDICATOR, 3, (intptr_t)&start) && start > 0) {
        IND_ERR = start; IND_WARN = start + 1; IND_INFO = start + 2;
    }
    g_indAllocated = true;   // fallback 20/21/22 stays when allocation failed
}

static void configureIndicators(NppHandle sci) {
    Sci(sci, SCI_INDICSETSTYLE, (uintptr_t)IND_ERR,  INDIC_SQUIGGLE);
    Sci(sci, SCI_INDICSETFORE,  (uintptr_t)IND_ERR,  0x0000FF);
    Sci(sci, SCI_INDICSETSTYLE, (uintptr_t)IND_WARN, INDIC_SQUIGGLE);
    Sci(sci, SCI_INDICSETFORE,  (uintptr_t)IND_WARN, 0x0080FF);
    Sci(sci, SCI_INDICSETSTYLE, (uintptr_t)IND_INFO, INDIC_SQUIGGLE);
    Sci(sci, SCI_INDICSETFORE,  (uintptr_t)IND_INFO, 0xC08030);
    // Shared dwell: tighten-only (never raise another plugin's faster dwell).
    if (Sci(sci, SCI_GETMOUSEDWELLTIME) > 400)
        Sci(sci, SCI_SETMOUSEDWELLTIME, 400);
}

static int docPos(NppHandle sci, int line, int col) {
    int lsp = (int)Sci(sci, SCI_POSITIONFROMLINE, (uintptr_t)(line - 1));
    return lsp + (col - 1);
}

static void applyDiagnostics(NppHandle sci) {
    int len = (int)Sci(sci, SCI_GETLENGTH);
    int inds[3] = { IND_ERR, IND_WARN, IND_INFO };
    for (int k = 0; k < 3; k++) {
        Sci(sci, SCI_SETINDICATORCURRENT, (uintptr_t)inds[k]);
        Sci(sci, SCI_INDICATORCLEARRANGE, 0, len);
    }
    for (int k = 0; k < g_nDiags; k++) {
        Diag *d = &g_diags[k];
        d->startPos = docPos(sci, d->line, d->col);
        d->endPos   = docPos(sci, d->eline, d->ecol);
        if (d->endPos <= d->startPos) d->endPos = d->startPos + 1;
        int ind = (d->sev == 'E') ? IND_ERR : (d->sev == 'I') ? IND_INFO : IND_WARN;
        Sci(sci, SCI_SETINDICATORCURRENT, (uintptr_t)ind);
        Sci(sci, SCI_INDICATORFILLRANGE, (uintptr_t)d->startPos, d->endPos - d->startPos);
    }
}

// Prefer an olint beside the dylib, so a release is one zip and no PATH
// setup. Otherwise fall back to bare `olint` on $PATH.
static std::string getOlintExe() {
    Dl_info info;
    if (dladdr((const void *)&PLUGIN_NAME, &info) && info.dli_fname) {
        std::string dir(info.dli_fname);
        size_t slash = dir.find_last_of('/');
        if (slash != std::string::npos) {
            dir.resize(slash);
            std::string cand = dir + "/olint";
            struct stat st {};
            if (stat(cand.c_str(), &st) == 0 && (st.st_mode & S_IXUSR))
                return cand;
        }
    }
    return "olint";
}

// Run olint and capture stdout+stderr with a 5 s watchdog; false when it
// could not be launched (missing binary: linting silently off, upstream).
static bool runCapture(const std::string &exe, const std::string &file, std::string &out) {
    @autoreleasepool {
        NSTask *task = [[NSTask alloc] init];
        if (exe.find('/') != std::string::npos) {
            task.executableURL = [NSURL fileURLWithPath:[NSString stringWithUTF8String:exe.c_str()]];
            task.arguments = @[@"-f", @"json", [NSString stringWithUTF8String:file.c_str()]];
        } else {
            task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/env"];
            task.arguments = @[[NSString stringWithUTF8String:exe.c_str()], @"-f", @"json",
                               [NSString stringWithUTF8String:file.c_str()]];
        }
        NSPipe *pipe = [NSPipe pipe];
        task.standardOutput = pipe;
        task.standardError = pipe;
        NSError *err = nil;
        if (![task launchAndReturnError:&err])
            return false;
        // Read on a worker (the pipe can fill); watchdog kills a hung linter.
        __block NSData *data = nil;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        NSFileHandle *fh = pipe.fileHandleForReading;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            data = [fh readDataToEndOfFile];
            dispatch_semaphore_signal(done);
        });
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) != 0) {
            [task terminate];
            dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC));
        }
        [task waitUntilExit];
        if (!data)
            return false;
        out.assign((const char *)data.bytes, data.length);
        // /usr/bin/env exits 127 with nothing useful when the tool is absent.
        if (exe.find('/') == std::string::npos && task.terminationStatus == 127)
            return false;
        return true;
    }
}

static void lintWithOlint(NppHandle sci) {
    char path[4096] = {0};
    Npp(NPPM_GETFULLCURRENTPATH, (uintptr_t)sizeof(path), (intptr_t)path);
    if (!path[0])
        return;
    std::string out;
    if (!runCapture(getOlintExe(), path, out))
        return;   // olint not available: linting silently off
    parseDiagnostics(out.c_str(), (int)out.size());
    allocateIndicators();
    configureIndicators(sci);
    applyDiagnostics(sci);
}

static void onDwell(NppHandle sci, int pos) {
    for (int k = 0; k < g_nDiags; k++) {
        Diag *d = &g_diags[k];
        if (pos >= d->startPos && pos < d->endPos) {
            Sci(sci, SCI_CALLTIPSHOW, (uintptr_t)pos, (intptr_t)d->msg);
            g_tipShown = true;
            return;
        }
    }
}

/* ---- commands ---- */
static void cmdLintNow() {
    NppHandle sci = CurrentSci();
    if (sci && CurrentIsOCaml())
        lintWithOlint(sci);
}

// plugins/Config/OCamlLexer.xml is load-bearing (the host refuses a lexer
// plugin without it). Release zips ship it; this re-copies it only when it
// is MISSING, so hand-edited colours survive.
static void ensureConfigXml() {
    char dir[2048] = {0};
    Npp(NPPM_GETPLUGINSCONFIGDIR, (uintptr_t)sizeof(dir), (intptr_t)dir);
    if (!dir[0])
        return;
    std::string dest = std::string(dir) + "/OCamlLexer.xml";
    struct stat st {};
    if (stat(dest.c_str(), &st) == 0)
        return;
    Dl_info info;
    if (!dladdr((const void *)&PLUGIN_NAME, &info) || !info.dli_fname)
        return;
    std::string src(info.dli_fname);
    size_t slash = src.find_last_of('/');
    if (slash == std::string::npos)
        return;
    src.resize(slash);
    src += "/resources/OCamlLexer.xml";
    @autoreleasepool {
        [[NSFileManager defaultManager]
            copyItemAtPath:[NSString stringWithUTF8String:src.c_str()]
                    toPath:[NSString stringWithUTF8String:dest.c_str()]
                     error:nil];
    }
}

/* ---- exports ---- */
extern "C" {

NPP_EXPORT void setInfo(NppData nd) {
    g_nppData = nd;
    ensureConfigXml();
}

NPP_EXPORT const char *getName() { return PLUGIN_NAME; }

NPP_EXPORT FuncItem *getFuncsArray(int *n) {
    memset(g_funcItems, 0, sizeof(g_funcItems));
    strncpy(g_funcItems[0]._itemName, "Lint now (olint)", NPP_MENU_ITEM_SIZE - 1);
    g_funcItems[0]._pFunc = cmdLintNow;
    *n = 1;
    return g_funcItems;
}

NPP_EXPORT void beNotified(SCNotification *nt) {
    if (!nt)
        return;
    unsigned int code = nt->nmhdr.code;
    NppHandle sci = CurrentSci();
    if (!sci)
        return;

    if (code == NPPN_BUFFERACTIVATED || code == NPPN_FILEOPENED || code == NPPN_FILESAVED) {
        if (CurrentIsOCaml())
            lintWithOlint(sci);
    } else if (code == SCN_DWELLSTART) {
        if (CurrentIsOCaml())
            onDwell(sci, (int)nt->position);
    } else if (code == SCN_DWELLEND) {
        if (g_tipShown) {
            Sci(sci, SCI_CALLTIPCANCEL);
            g_tipShown = false;
        }
    }
}

NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) { return 1; }

} /* extern "C" */
