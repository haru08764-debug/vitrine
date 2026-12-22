#include <assert.h>
#include <stdio.h>
#include "../../tweak/Sources/Shared/Player/TitleButtonRules.h"

int main(void) {
    const SGTitleButtonSlot spacer = {0, false}, one = {1, false}, two = {2, false}, label = {0, true}, mixed = {1, true};
    assert(SGTitleButtonsDecide(NULL, 0) == SGTitleButtonsNoMatch);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){spacer}, 1) == SGTitleButtonsNoMatch);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){label}, 1) == SGTitleButtonsNoMatch);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){one}, 1) == SGTitleButtonsMatch);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){one, one}, 2) == SGTitleButtonsMatch);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){spacer, two, spacer}, 3) == SGTitleButtonsMatch);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){one, spacer, one}, 3) == SGTitleButtonsMatch);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){two, one}, 2) == SGTitleButtonsUnsafe);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){one, one, one}, 3) == SGTitleButtonsUnsafe);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){one, label}, 2) == SGTitleButtonsUnsafe);
    assert(SGTitleButtonsDecide((SGTitleButtonSlot[]){mixed}, 1) == SGTitleButtonsUnsafe);
    puts("11 title-button slot policy checks passed");
}
