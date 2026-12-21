#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <string.h>

// Known metadata labels, not arbitrary colon-bearing lyric text.
typedef enum { SGCreditNotMetadata, SGCreditLyricist, SGCreditComposer, SGCreditBoth, SGCreditArrangement } SGCreditLineKind;
static inline SGCreditLineKind SGCreditClassify(const char *line, const char **value) {
    static const struct {const char *label; SGCreditLineKind kind;} tags[] = {
        {"词",SGCreditLyricist},{"詞",SGCreditLyricist},{"作词",SGCreditLyricist},{"作詞",SGCreditLyricist},
        {"填词",SGCreditLyricist},{"填詞",SGCreditLyricist},{"曲",SGCreditComposer},{"作曲",SGCreditComposer},
        {"词曲",SGCreditBoth},{"詞曲",SGCreditBoth},{"作词作曲",SGCreditBoth},{"作詞作曲",SGCreditBoth},
        {"作詞・作曲",SGCreditBoth},{"编曲",SGCreditArrangement},{"編曲",SGCreditArrangement}
    };
    if (value) *value = NULL;
    if (!line) return SGCreditNotMetadata;
    for (size_t i = 0; i < sizeof tags / sizeof *tags; i++) {
        size_t len = strlen(tags[i].label);
        if (strncmp(line, tags[i].label, len)) continue;
        const char *rest = line + len;
        while (*rest == ' ' || *rest == '\t') rest++;
        if (*rest == ':') rest++;
        else if (strncmp(rest, "：", strlen("：")) == 0) rest += strlen("：");
        else continue;
        while (*rest == ' ' || *rest == '\t') rest++;
        if (*rest) {
            if (value) *value = rest;
            return tags[i].kind;
        }
    }
    return SGCreditNotMetadata;
}

// A bounded preamble followed by body. An arrangement-only or metadata-only block is not stripped.
static inline size_t SGCreditPreambleLength(const SGCreditLineKind *kinds, size_t count) {
    bool hasWriter = false;
    size_t i = 0;
    for (; i < count && i < 8 && kinds[i] != SGCreditNotMetadata; i++) hasWriter |= kinds[i] != SGCreditArrangement;
    return hasWriter && i < count && kinds[i] == SGCreditNotMetadata ? i : 0;
}
