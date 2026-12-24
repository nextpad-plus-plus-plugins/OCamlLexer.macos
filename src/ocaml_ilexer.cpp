/*
 * ocaml_ilexer.cpp -- OCaml as a Lexilla ILexer5 lexer (macOS port).
 * Original: Apache-2.0, Zaneham. The plugin half (olint runner, squiggle
 * indicators, dwell calltips) lives in OCamlLexerPlugin.mm; this file is the
 * lexer + the Lexilla exports, compiled against the HOST's headers because
 * the ILexer5 the factory returns crosses the dylib boundary into the host's
 * NppExternalLexerManager.
 */

#include <stdint.h>

#include "ILexer.h"
#include "Lexilla.h"
#include "NppPluginInterfaceMac.h"
#include "ocaml_core.h"

#include <cstring>

using namespace Scintilla;

namespace {

/* Style names handed to Notepad++. Order MUST match the S_* enum. */
static const char *kStyleNames[OCAML_NUM_STYLES] = {
    "default", "keyword", "comment", "string", "char",
    "number", "operator", "typevar", "module"
};

#define OCAML_LEXER_ID 9002
#define MAX_FOLD_DEPTH  0x0FF
#define SC_FOLDLEVELBASE        0x400
#define SC_FOLDLEVELWHITEFLAG   0x1000
#define SC_FOLDLEVELHEADERFLAG  0x2000
#define SC_FOLDLEVELNUMBERMASK  0x0FFF

static bool isFoldOpener(const char *w, int len) {
    return (len == 5 && memcmp(w, "begin",  5) == 0) ||
           (len == 6 && memcmp(w, "struct", 6) == 0) ||
           (len == 3 && memcmp(w, "sig",    3) == 0) ||
           (len == 6 && memcmp(w, "object", 6) == 0);
}

static int FoldDelta(IDocument *pAccess, Sci_Position line) {
    const Sci_Position ls = pAccess->LineStart(line);
    const Sci_Position le = pAccess->LineEnd(line);

    int delta = 0;
    Sci_Position p = ls;
    while (p < le) {
        if (pAccess->StyleAt(p) != S_KEYWORD) { p++; continue; }
        const Sci_Position start = p;
        while (p < le && pAccess->StyleAt(p) == S_KEYWORD) p++;
        const int len = (int)(p - start);
        if (len > 0 && len <= 6) {
            char w[8];
            pAccess->GetCharRange(w, start, len);
            if (isFoldOpener(w, len))                    delta++;
            else if (len == 3 && memcmp(w, "end", 3) == 0) delta--;
        }
    }

    /* Multi-line comments fold too, and Lex already worked out where they
     * run: a positive line state means the line ended inside one. */
    const int before = (line > 0) ? pAccess->GetLineState(line - 1) : ST_NORMAL;
    const int after  = pAccess->GetLineState(line);
    if      (before <= 0 && after >  0) delta++;
    else if (before >  0 && after <= 0) delta--;

    return delta;
}


class LexerOCaml : public ILexer5 {
public:
    LexerOCaml() {}
    virtual ~LexerOCaml() {}

    /* ---- ILexer4 ---- */
    int SCI_METHOD Version() const override { return lvRelease5; }
    void SCI_METHOD Release() override { delete this; }

    const char * SCI_METHOD PropertyNames() override { return ""; }
    int SCI_METHOD PropertyType(const char *) override { return 0; }
    const char * SCI_METHOD DescribeProperty(const char *) override { return ""; }
    Sci_Position SCI_METHOD PropertySet(const char *, const char *) override { return -1; }
    const char * SCI_METHOD DescribeWordListSets() override { return ""; }
    Sci_Position SCI_METHOD WordListSet(int, const char *) override { return -1; }

    void SCI_METHOD Lex(Sci_PositionU startPos, Sci_Position lengthDoc,
                        int initStyle, IDocument *pAccess) override;
    void SCI_METHOD Fold(Sci_PositionU startPos, Sci_Position lengthDoc,
                         int /*initStyle*/, IDocument *pAccess) override {
        const Sci_Position docLen = pAccess->Length();
        Sci_Position endPos = (Sci_Position)startPos + lengthDoc;
        if (endPos > docLen) endPos = docLen;

        const Sci_Position startLine = pAccess->LineFromPosition((Sci_Position)startPos);
        const Sci_Position endLine =
            pAccess->LineFromPosition(endPos > 0 ? endPos - 1 : 0);

        int depth = 0;
        if (startLine > 0) {
            const int prev = pAccess->GetLevel(startLine - 1);
            depth = (prev & SC_FOLDLEVELNUMBERMASK) - SC_FOLDLEVELBASE
                  + FoldDelta(pAccess, startLine - 1);
        }
        if (depth < 0) depth = 0;

        for (Sci_Position line = startLine; line <= endLine; line++) {
            const int delta = FoldDelta(pAccess, line);

            int n = depth;
            if (n > MAX_FOLD_DEPTH) n = MAX_FOLD_DEPTH;
            int level = SC_FOLDLEVELBASE + n;
            if (delta > 0) level |= SC_FOLDLEVELHEADERFLAG;
            if (pAccess->LineEnd(line) == pAccess->LineStart(line))
                level |= SC_FOLDLEVELWHITEFLAG;
            pAccess->SetLevel(line, level);

            depth += delta;
            if (depth < 0) depth = 0;
        }

        const Sci_Position lastLine = pAccess->LineFromPosition(docLen);
        if (endLine < lastLine) {
            int n = depth;
            if (n > MAX_FOLD_DEPTH) n = MAX_FOLD_DEPTH;
            const int flags = pAccess->GetLevel(endLine + 1) & ~SC_FOLDLEVELNUMBERMASK;
            pAccess->SetLevel(endLine + 1, (SC_FOLDLEVELBASE + n) | flags);
        }
    }

    void * SCI_METHOD PrivateCall(int, void *) override { return nullptr; }
    int SCI_METHOD LineEndTypesSupported() override { return 0; }

    int SCI_METHOD AllocateSubStyles(int, int) override { return -1; }
    int SCI_METHOD SubStylesStart(int) override { return -1; }
    int SCI_METHOD SubStylesLength(int) override { return 0; }
    int SCI_METHOD StyleFromSubStyle(int subStyle) override { return subStyle; }
    int SCI_METHOD PrimaryStyleFromStyle(int style) override { return style; }
    void SCI_METHOD FreeSubStyles() override {}
    void SCI_METHOD SetIdentifiers(int, const char *) override {}
    int SCI_METHOD DistanceToSecondaryStyles() override { return 0; }
    const char * SCI_METHOD GetSubStyleBases() override { return ""; }

    int SCI_METHOD NamedStyles() override { return OCAML_NUM_STYLES; }
    const char * SCI_METHOD NameOfStyle(int style) override {
        return (style >= 0 && style < OCAML_NUM_STYLES) ? kStyleNames[style] : "";
    }
    const char * SCI_METHOD TagsOfStyle(int) override { return ""; }
    const char * SCI_METHOD DescriptionOfStyle(int) override { return ""; }

    /* ---- ILexer5 ---- */
    const char * SCI_METHOD GetName() override { return "OCaml"; }
    int SCI_METHOD GetIdentifier() override { return OCAML_LEXER_ID; }
    const char * SCI_METHOD PropertyGet(const char *) override { return ""; }
};

void SCI_METHOD LexerOCaml::Lex(Sci_PositionU startPos, Sci_Position lengthDoc,
                                int /*initStyle*/, IDocument *pAccess) {
    const Sci_Position docLen = pAccess->Length();
    const Sci_Position startLine = pAccess->LineFromPosition((Sci_Position)startPos);

    Sci_Position endPos = (Sci_Position)startPos + lengthDoc;
    if (endPos > docLen) endPos = docLen;
    const Sci_Position endLine =
        pAccess->LineFromPosition(endPos > 0 ? endPos - 1 : 0);

    /* Resume from the previous line, so re-lexing a slice mid-document
     * picks up mid-comment or mid-string. Negative means string. */
    int prevState = (startLine > 0) ? pAccess->GetLineState(startLine - 1) : ST_NORMAL;

    for (Sci_Position line = startLine; line <= endLine; line++) {
        const Sci_Position ls = pAccess->LineStart(line);
        const Sci_Position lnext = pAccess->LineStart(line + 1);
        int rawLen = (int)(lnext - ls);

        if (rawLen <= 0) {
            pAccess->StartStyling(ls);
            pAccess->SetLineState(line, ST_NORMAL);
            prevState = ST_NORMAL;
            continue;
        }
        if (rawLen > MAX_LINE - 1) rawLen = MAX_LINE - 1;

        char buf[MAX_LINE];
        char sty[MAX_LINE];
        pAccess->GetCharRange(buf, ls, rawLen);
        buf[rawLen] = '\0';

        int n = rawLen;
        while (n > 0 && (buf[n - 1] == '\r' || buf[n - 1] == '\n')) n--;

        memset(sty, S_DEFAULT, rawLen);
        const int newState = LexLine(buf, sty, n, prevState);

        pAccess->StartStyling(ls);
        pAccess->SetStyles(rawLen, sty);

        pAccess->SetLineState(line, newState);
        prevState = newState;
    }
}

LexerOCaml *FactoryOCaml() { return new LexerOCaml(); }

} /* anonymous namespace */

/* ---- Lexilla exports (Notepad++ loads these) ---- */

extern "C" {

NPP_EXPORT ILexer5 * LEXILLA_CALL CreateLexer(const char *name) {
    if (name && strcasecmp(name, "OCaml") == 0) return FactoryOCaml();
    return nullptr;
}

NPP_EXPORT int LEXILLA_CALL GetLexerCount(void) { return 1; }

NPP_EXPORT void LEXILLA_CALL GetLexerName(unsigned int index, char *name, int buflength) {
    if (buflength <= 0) return;
    name[0] = '\0';
    if (index == 0) {
        strncpy(name, "OCaml", buflength - 1);
        name[buflength - 1] = '\0';
    }
}

NPP_EXPORT LexerFactoryFunction LEXILLA_CALL GetLexerFactory(unsigned int index) {
    return (index == 0) ? reinterpret_cast<LexerFactoryFunction>(FactoryOCaml) : nullptr;
}

NPP_EXPORT const char * LEXILLA_CALL GetNameSpace(void) { return ""; }
NPP_EXPORT const char * LEXILLA_CALL GetLibraryPropertyNames(void) { return ""; }
NPP_EXPORT void LEXILLA_CALL SetLibraryProperty(const char *, const char *) {}

} /* extern "C" */
