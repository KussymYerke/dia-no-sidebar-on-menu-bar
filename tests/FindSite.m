// Runs NoSidebarOnMenuBar.m's search against a Dia binary on disk and checks the rewrite, without launching Dia.
// Usage: tests/check.sh [path to Dia.app]
#define NM_NO_RUNTIME 1
#import "../NoSidebarOnMenuBar.m"
#import <mach-o/fat.h>
#import <mach-o/loader.h>

static int failures;
#define CHECK(ok, ...) do { if (ok) printf("ok    "); else { printf("FAIL  "); failures++; } printf(__VA_ARGS__); printf("\n"); } while (0)

typedef struct { uint64_t address, size, offset; } Segment;
static Segment segments[32];
static char segmentNames[32][17];
static uint32_t segmentCount;
static const uint8_t *image;

static const void *AtAddress(uint64_t address) {
    for (uint32_t i = 0; i < segmentCount; i++)
        if (address >= segments[i].address && address < segments[i].address + segments[i].size)
            return image + segments[i].offset + (address - segments[i].address);
    return NULL;
}

// The address of the first rebased pointer in __DATA to `target`, or 0. Pointers here are chained fixups: the low 36
// bits of a rebase are its target's offset from the image base, and bit 63 marks a bind instead.
static uint64_t PointerTo(uint64_t target, uint64_t base, uint64_t after) {
    for (uint32_t s = 0; s < segmentCount; s++) {
        if (strncmp(segmentNames[s], "__DATA", 6)) continue;
        const uint64_t *word = (const void *)(image + segments[s].offset);
        for (uint64_t i = 0; i < segments[s].size / 8; i++) {
            uint64_t at = segments[s].address + 8 * i;
            if (at > after && !(word[i] >> 63) && (word[i] & 0xfffffffffULL) == target - base) return at;
        }
    }
    return 0;
}

static const char *StringAt(uint64_t pointerAddress, uint64_t base) {
    const uint64_t *pointer = AtAddress(pointerAddress);
    return pointer ? AtAddress(base + (*pointer & 0xfffffffffULL)) : NULL;
}

// The ObjC ivar whose offset variable lives at `address`, and the class it belongs to: ivar_t is {offset, name, type,
// alignment, size} in a list headed {entsize 32, count}, and a class_ro_t points at that list from its 0x30 field.
static NSString *IvarAt(uint64_t address, uint64_t base, NSString **owner) {
    uint64_t ivar = PointerTo(address, base, 0);
    const char *name = ivar ? StringAt(ivar + 8, base) : NULL;
    if (!name) return nil;
    for (uint64_t list = ivar - 8; list + 0x1000 * 32 > ivar; list -= 32) {
        const uint32_t *header = AtAddress(list);
        if (!header) break;
        if (header[0] != 32 || header[1] == 0 || list + 8 + 32 * (uint64_t)header[1] <= ivar) continue;
        uint64_t ro = 0;
        while ((ro = PointerTo(list, base, ro))) {
            const char *className = StringAt(ro - 0x30 + 0x18, base);
            if (className) { *owner = @(className); break; }
        }
        break;
    }
    return @(name);
}

int main(int argc, const char **argv) {
    if (argc < 2) return fprintf(stderr, "usage: %s <Dia executable>\n", argv[0]), 2;
    NSData *file = [NSData dataWithContentsOfFile:@(argv[1]) options:NSDataReadingMappedIfSafe error:nil];
    if (!file) return fprintf(stderr, "can't read %s\n", argv[1]), 2;
    image = file.bytes;
    uint32_t magic = *(const uint32_t *)image;
    if (magic == FAT_CIGAM || magic == FAT_MAGIC) {  // universal binary: use the arm64 slice
        const struct fat_header *fat = (const void *)image;
        const struct fat_arch *arch = (const void *)(fat + 1);
        const uint8_t *slice = NULL;
        for (uint32_t i = 0; i < OSSwapBigToHostInt32(fat->nfat_arch); i++)
            if (OSSwapBigToHostInt32(arch[i].cputype) == CPU_TYPE_ARM64) slice = image + OSSwapBigToHostInt32(arch[i].offset);
        if (!slice) return fprintf(stderr, "no arm64 slice\n"), 2;
        image = slice;
    }
    const struct mach_header_64 *header = (const void *)image;
    if (header->magic != MH_MAGIC_64) return fprintf(stderr, "not a 64-bit Mach-O\n"), 2;
    const struct load_command *command = (const void *)(header + 1);
    const struct section_64 *textSection = NULL;
    uint64_t base = 0;
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const void *)((const uint8_t *)command + command->cmdsize)) {
        if (command->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *segment = (const void *)command;
        if (segmentCount < 32) {
            segments[segmentCount] = (Segment){segment->vmaddr, segment->filesize, segment->fileoff};
            strlcpy(segmentNames[segmentCount++], segment->segname, 17);
        }
        if (!strncmp(segment->segname, "__TEXT", 16)) base = segment->vmaddr;
        const struct section_64 *section = (const void *)(segment + 1);
        for (uint32_t s = 0; s < segment->nsects; s++)
            if (!strncmp(section[s].segname, "__TEXT", 16) && !strncmp(section[s].sectname, "__text", 16)) textSection = section + s;
    }
    if (!textSection) return fprintf(stderr, "no __TEXT,__text\n"), 2;

    NSUInteger words = textSection->size / 4;
    uint32_t *text = malloc(textSection->size);
    memcpy(text, image + textSection->offset, textSection->size);
    uint64_t address = textSection->addr;

    uint32_t patched = 0;
    uint64_t ivarOffsetAddress = 0;
    int64_t site = NMFindIn(text, words, address, &patched, &ivarOffsetAddress);
    CHECK(site >= 0, "finds Dia's full screen menu bar lock code exactly once");
    if (site < 0) return 1;
    int64_t release = site + NMBranchTarget(text[site]);
    printf("      at %#llx: %08x -> %08x (tbz w0, #0, %#llx -> b %#llx)\n", address + 4 * (uint64_t)site, text[site], patched,
           address + 4 * (uint64_t)release, address + 4 * (uint64_t)release);
    CHECK((patched & 0xfc000000) == 0x14000000 && site + NMSigned(patched & 0x3ffffff, 26) == release,
          "the new instruction is a plain branch to the same place");

    NSString *owner = nil, *ivar = IvarAt(ivarOffsetAddress, base, &owner);
    printf("      loads the ivar offset at %#llx: %s.%s\n", ivarOffsetAddress, owner.UTF8String ?: "?", ivar.UTF8String ?: "(no ivar found)");
    CHECK([ivar isEqualToString:@(NMIvarName)], "that offset is %s's", NMIvarName);
    CHECK([owner isEqualToString:@(NMClassName)], "and the ivar belongs to %s, the class the tweak checks at launch", NMClassName);

    uint32_t original = text[site];
    text[site] = patched;
    uint64_t again = 0;
    CHECK(NMFindIn(text, words, address, &patched, &again) < 0, "doesn't find it again once patched");
    text[site] = original;

    printf("%s\n", failures ? "Some checks failed." : "All checks passed.");
    return failures ? 1 : 0;
}
