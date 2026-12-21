#include <assert.h>
#include <stdio.h>
#include "../../tweak/Sources/Shared/LyricsSources/SongwritingCreditRules.h"

static size_t prefix(const char *const *lines, size_t count) {
    assert(count <= 9);
    SGCreditLineKind kinds[9];
    for (size_t i = 0; i < count; i++) kinds[i] = SGCreditClassify(lines[i], NULL);
    return SGCreditPreambleLength(kinds, count);
}

int main(void) {
    const char *lines[] = {"词： Ayase", "曲 : Ayase", "编曲：Ayase", "Test lyric", "作曲：kept after body"};
    assert(prefix(lines, 5) == 3);
    assert(prefix(lines, 3) == 0);
    const char *separate[] = {"填詞: 出典の表記", "作曲：Other", "♪"};
    assert(prefix(separate, 3) == 2);
    const char *arrangementOnly[] = {"編曲：Example", "Synthetic lyric"};
    assert(prefix(arrangementOnly, 2) == 0);
    const char *notLeading[] = {"First lyric", "曲: Actor", "Next lyric"};
    assert(prefix(notLeading, 3) == 0);
    assert(SGCreditClassify("作詞への想い：歌う", NULL) == SGCreditNotMetadata);
    assert(SGCreditClassify("曲：", NULL) == SGCreditNotMetadata);
    assert(SGCreditClassify("編曲\t: Example", NULL) == SGCreditArrangement);
    const char *name = NULL;
    assert(SGCreditClassify("词：Ayase", &name) == SGCreditLyricist && !strcmp(name, "Ayase"));
    assert(SGCreditClassify("曲：別名", &name) == SGCreditComposer && !strcmp(name, "別名"));
    assert(SGCreditClassify("作詞・作曲：Ayase", &name) == SGCreditBoth && !strcmp(name, "Ayase"));
    puts("Songwriting credit boundaries and roles: 11 checks passed");
}
