#pragma once
#include <stdbool.h>
#include <stddef.h>

// Summaries of arranged siblings after the verified title item, in stack order.
typedef struct {
    unsigned actions;
    bool otherContent;
} SGTitleButtonSlot;

typedef enum { SGTitleButtonsNoMatch, SGTitleButtonsUnsafe, SGTitleButtonsMatch } SGTitleButtonDecision;

static inline SGTitleButtonDecision SGTitleButtonsDecide(const SGTitleButtonSlot *slots, size_t count) {
    unsigned actions = 0;
    bool mixed = false;
    for (size_t i = 0; i < count; i++) {
        if (slots[i].actions > 2 - actions) return SGTitleButtonsUnsafe;
        actions += slots[i].actions;
        mixed |= slots[i].otherContent;
    }
    if (!actions) return SGTitleButtonsNoMatch;
    return mixed ? SGTitleButtonsUnsafe : SGTitleButtonsMatch;
}
