#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <string.h>
#import <dlfcn.h>
#import "SGRebind.h"
#import "SGLog.h"

// Spotify's own executable. Run inside a container app (LiveContainer), the process's MH_EXECUTE is the container's,
// and Spotify's binary is loaded as an image of its own: it is found by the path the app's bundle says it has.
static const struct mach_header_64 *mainExecutable(intptr_t *slide) {
    NSString *path = NSBundle.mainBundle.executablePath;
    const char *want = path.UTF8String;
    const char *leaf = path.lastPathComponent.UTF8String;
    NSString *appLeaf = path.stringByDeletingLastPathComponent.lastPathComponent;
    int best = -1;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header *header = _dyld_get_image_header(i);
        const char *name = _dyld_get_image_name(i);
        if (header->magic != MH_MAGIC_64 || !name || !want) continue;
        if (strcmp(name, want) == 0) { best = (int)i; break; }
        NSString *image = @(name);
        if (best < 0 && [image.lastPathComponent isEqualToString:@(leaf)] && [image.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:appLeaf]) best = (int)i;
    }
    if (best >= 0) {
        static BOOL logged;
        if (!logged) { logged = YES; SGLog(@"rebind: Spotify's binary is image %d, %s (type %u)", best, _dyld_get_image_name(best), ((const struct mach_header *)_dyld_get_image_header(best))->filetype); }
        *slide = _dyld_get_image_vmaddr_slide(best);
        return (const struct mach_header_64 *)_dyld_get_image_header(best);
    }
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header *header = _dyld_get_image_header(i);
        if (header->magic != MH_MAGIC_64 || header->filetype != MH_EXECUTE) continue;
        *slide = _dyld_get_image_vmaddr_slide(i);
        return (const struct mach_header_64 *)header;
    }
    return NULL;
}

// Writes one pointer, making its page writable first; a page dyld made read only after binding
// (__DATA_CONST, __AUTH_CONST) is copied and made read only again.
static BOOL writeSlot(void **slot, void *value, BOOL readOnly) {
    vm_size_t page = vm_page_size;
    vm_address_t start = (vm_address_t)slot & ~(page - 1);
    kern_return_t result = vm_protect(mach_task_self(), start, page, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (result != KERN_SUCCESS) {
        SGLog(@"rebind: vm_protect failed (%d)", result);
        return NO;
    }
    *slot = value;
    if (readOnly) vm_protect(mach_task_self(), start, page, FALSE, VM_PROT_READ);
    return YES;
}

BOOL SGRebindImport(const char *symbol, void *replacement, void **original) {
    intptr_t slide = 0;
    const struct mach_header_64 *header = mainExecutable(&slide);
    if (!header) { SGLog(@"rebind %s: no main executable found", symbol); return NO; }

    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    const struct load_command *command = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const struct load_command *)((const char *)command + command->cmdsize)) {
        if (command->cmd == LC_SEGMENT_64 && strcmp(((const struct segment_command_64 *)command)->segname, SEG_LINKEDIT) == 0) {
            linkedit = (const struct segment_command_64 *)command;
        } else if (command->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)command;
        } else if (command->cmd == LC_DYSYMTAB) {
            dysymtab = (const struct dysymtab_command *)command;
        }
    }
    if (!linkedit || !symtab || !dysymtab || !dysymtab->nindirectsyms) { SGLog(@"rebind %s: the executable has no symbol tables to read", symbol); return NO; }

    uintptr_t base = (uintptr_t)slide + (uintptr_t)(linkedit->vmaddr - linkedit->fileoff);
    const struct nlist_64 *symbols = (const struct nlist_64 *)(base + symtab->symoff);
    const char *strings = (const char *)(base + symtab->stroff);
    const uint32_t *indirect = (const uint32_t *)(base + dysymtab->indirectsymoff);

    // The symbol's index once, among the undefined ones, rather than a name compared per slot.
    uint32_t wanted = UINT32_MAX;
    for (uint32_t i = dysymtab->iundefsym; i < dysymtab->iundefsym + dysymtab->nundefsym && i < symtab->nsyms; i++) {
        uint32_t offset = symbols[i].n_un.n_strx;
        if (offset >= symtab->strsize) continue;
        const char *name = strings + offset;
        if (name[0] == '_' && strcmp(name + 1, symbol) == 0) {
            wanted = i;
            break;
        }
    }
    if (wanted == UINT32_MAX) { SGLog(@"rebind %s: the executable does not import it", symbol); return NO; }

    BOOL rebound = NO;
    unsigned slotsFound = 0, writesFailed = 0;
    command = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const struct load_command *)((const char *)command + command->cmdsize)) {
        if (command->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
        BOOL readOnly = strcmp(segment->segname, "__DATA_CONST") == 0 || strcmp(segment->segname, "__AUTH_CONST") == 0;
        const struct section_64 *section = (const struct section_64 *)(segment + 1);
        for (uint32_t s = 0; s < segment->nsects; s++, section++) {
            uint32_t type = section->flags & SECTION_TYPE;
            if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
            void **slots = (void **)((uintptr_t)slide + section->addr);
            uint64_t count = section->size / sizeof(void *);
            for (uint64_t k = 0; k < count; k++) {
                uint64_t entry = (uint64_t)section->reserved1 + k;
                if (entry >= dysymtab->nindirectsyms || indirect[entry] != wanted) continue;
                if (slots[k] == replacement) continue;
                void *held = slots[k];
                slotsFound++;
                if (!writeSlot(&slots[k], replacement, readOnly)) { writesFailed++; continue; }
                if (original && !*original) *original = held;
                rebound = YES;
            }
        }
    }
    if (rebound) {
        SGLog(@"rebind %s: %u slot(s) rebound", symbol, slotsFound - writesFailed);
        return YES;
    }
    // The slots could not be written (a page dyld keeps read only): dyld's own interposing writes them itself.
    typedef struct { const void *replacement; const void *replacee; } Tuple;
    typedef void (*Interpose)(const struct mach_header *, const Tuple *, size_t);
    Interpose interpose = (Interpose)dlsym(RTLD_DEFAULT, "dyld_dynamic_interpose");
    void *real = dlsym(RTLD_DEFAULT, symbol);
    SGLog(@"rebind %s: %u slot(s) found, %u not writable; dyld_dynamic_interpose %@, symbol %@", symbol, slotsFound, writesFailed,
          interpose ? @"found" : @"missing", real ? @"found" : @"missing");
    if (!slotsFound || !interpose || !real) return NO;
    Tuple tuple = {replacement, real};
    interpose((const struct mach_header *)header, &tuple, 1);
    if (original && !*original) *original = real;
    return YES;
}
