// Don't Show Sidebar with Menu Bar: a DiaTweaks local tweak.
// https://github.com/KussymYerke/dia-no-sidebar-on-menu-bar
//
// In full screen with the sidebar hidden, pointing at the top of the screen to see the menu bar (the clock, a menu)
// also slides Dia's sidebar out. This tweak stops that. Pointing at the left edge still opens the sidebar as before.
//
// How it works. When macOS slides the full screen menu bar down, Dia's window controller (Window.WindowController)
// takes a "tab surface visibility lock", kept in its fullscreenMenuBarTabSurfaceVisibilityLockToken ivar, and a held
// lock forces the hidden sidebar (or hidden tab bar) to show. The method that does it starts like this:
//
//     adrp x8, …                ; the ivar's offset
//     ldr  x21, [x8, #…]
//     ldr  x20, [x20, x21]      ; the lock Dia holds now, if any
//     tbz  w0, #0, release      ; menu bar hidden: let go of the lock
//     cbnz x20, done            ; menu bar shown: take the lock unless already held
//     mov  w0, #1
//     mov  w1, #0
//
// The tweak turns that `tbz` into a plain `b release`, so the menu bar never takes the lock and any lock it held is
// let go. The edge hover that opens the sidebar is separate code and isn't touched. Turning the tweak off puts the
// `tbz` back.
//
// The place is found by the instructions above, and only if they occur exactly once and the ivar offset they load is
// that of Window.WindowController's fullscreenMenuBarTabSurfaceVisibilityLockToken. Otherwise the tweak changes nothing,
// stays off and shows as unavailable in Settings.

#import "StdPatch/StdPatch.h"
#import <objc/runtime.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <libkern/OSCacheControl.h>

extern DPPatch NMNoSidebarOnMenuBar;

typedef struct { uint32_t value, mask; } NMWord;

static const NMWord NMPattern[] = {
    {0x90000008, 0x9f00001f},  // adrp x8, …
    {0xf9400115, 0xffc003ff},  // ldr  x21, [x8, #…]
    {0xf8756a94, 0xffffffff},  // ldr  x20, [x20, x21]
    {0x36000000, 0xfff8001f},  // tbz  w0, #0, release
    {0xb5000014, 0xff00001f},  // cbnz x20, done
    {0x52800020, 0xffffffff},  // mov  w0, #1
    {0x52800001, 0xffffffff},  // mov  w1, #0
};
static const NSUInteger NMPatternCount = sizeof NMPattern / sizeof *NMPattern, NMBranchIndex = 3;
static const char *const NMClassName = "_TtC6Window16WindowController";  // Window.WindowController
static const char *const NMIvarName = "fullscreenMenuBarTabSurfaceVisibilityLockToken";

static int64_t NMSigned(uint64_t value, unsigned bits) { return (int64_t)(value << (64 - bits)) >> (64 - bits); }

// Where the `adrp` + `ldr` at `code` load from, given the address `code` runs at.
static uint64_t NMLoadedAddress(const uint32_t *code, uint64_t address) {
    uint64_t page = ((uint64_t)((code[0] >> 5) & 0x7ffff) << 2) | ((code[0] >> 29) & 3);
    return (address & ~(uint64_t)0xfff) + (uint64_t)(NMSigned(page, 21) << 12) + ((code[1] >> 10) & 0xfff) * 8;
}

static int64_t NMBranchTarget(uint32_t tbz) { return NMSigned((tbz >> 5) & 0x3fff, 14); }  // in words

// Finds the `tbz` in `text` (`words` long, running at `address`), and the `b` that replaces it. Returns its index, or -1.
// `ivarOffsetAddress` gets the address the pattern loads the ivar offset from.
static int64_t NMFindIn(const uint32_t *text, NSUInteger words, uint64_t address, uint32_t *patched, uint64_t *ivarOffsetAddress) {
    if (!text || words < NMPatternCount) return -1;
    int64_t found = -1;
    for (NSUInteger i = 0; i + NMPatternCount <= words; i++) {
        BOOL match = YES;
        for (NSUInteger k = 0; k < NMPatternCount && match; k++) match = (text[i + k] & NMPattern[k].mask) == NMPattern[k].value;
        if (!match) continue;
        if (found >= 0) return -1;
        found = (int64_t)i;
    }
    if (found < 0) return -1;
    int64_t branch = found + (int64_t)NMBranchIndex, offset = NMBranchTarget(text[branch]), release = branch + offset;
    if (release < 0 || release >= (int64_t)words || (text[release] & 0xff00001f) != 0xb4000014) return -1;  // cbz x20, done
    *patched = 0x14000000 | (uint32_t)(offset & 0x3ffffff);
    *ivarOffsetAddress = NMLoadedAddress(text + found, address + 4 * (uint64_t)found);
    return branch;
}

#ifndef NM_NO_RUNTIME

static uint32_t *NMSite, NMOriginal, NMPatched;
static BOOL NMSearched;

static uint32_t *NMLocate(void) {
    if (NMSearched) return NMSite;
    NMSearched = YES;
    Class controller = objc_getClass(NMClassName);
    Ivar ivar = controller ? class_getInstanceVariable(controller, NMIvarName) : NULL;
    if (!ivar) return NULL;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header *image = _dyld_get_image_header(i);
        if (!image || image->filetype != MH_EXECUTE) continue;
        unsigned long size = 0;
        uint32_t *text = (uint32_t *)getsectiondata((const struct mach_header_64 *)image, "__TEXT", "__text", &size);
        uint64_t ivarOffsetAddress = 0;
        int64_t index = NMFindIn(text, size / 4, (uint64_t)text, &NMPatched, &ivarOffsetAddress);
        if (index < 0 || *(const int64_t *)ivarOffsetAddress != (int64_t)ivar_getOffset(ivar)) return NULL;
        NMSite = text + index;
        NMOriginal = *NMSite;
        return NMSite;
    }
    return NULL;
}

static BOOL NMWrite(uint32_t from, uint32_t to) {
    if (!NMSite || *NMSite != from) return NO;
    mach_vm_address_t start = (mach_vm_address_t)NMSite & ~((mach_vm_address_t)vm_page_size - 1);
    if (mach_vm_protect(mach_task_self(), start, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) return NO;
    *NMSite = to;
    sys_icache_invalidate(NMSite, sizeof *NMSite);
    if (mach_vm_protect(mach_task_self(), start, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE) == KERN_SUCCESS) return YES;
    *NMSite = from;
    sys_icache_invalidate(NMSite, sizeof *NMSite);
    mach_vm_protect(mach_task_self(), start, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    return NO;
}

static void NMApply(DPPatch *patch) {
    if (!patch->on) return (void)NMWrite(NMPatched, NMOriginal);
    if (NMLocate()) return (void)NMWrite(NMOriginal, NMPatched);
    patch->unavailable = YES;
    DPSetPatch(patch, NO, !DPTesting);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:DPPatchesDidChangeNotification object:nil];
    });
}

static void NMInstall(void) {
    if (!NMNoSidebarOnMenuBar.on) return;
    if (NMLocate()) return NMApply(&NMNoSidebarOnMenuBar);
    NMNoSidebarOnMenuBar.unavailable = YES;
    NMNoSidebarOnMenuBar.on = NO;
    NSLog(@"DiaPatches: Don't Show Sidebar with Menu Bar doesn't know this Dia's full screen code, so it stays off");
}

static NSString *NMVerify(DPPatch *patch) {
    if (!NMSite) return patch->on ? @"the full screen menu bar code isn't where it was" : nil;
    if (patch->on) return *NMSite == NMPatched ? nil : @"the menu bar can still open the sidebar";
    return *NMSite == NMOriginal ? nil : @"the menu bar still can't open the sidebar";
}

DP_PATCH(NMNoSidebarOnMenuBar) {
    .key = @"noSidebarOnMenuBar",
    .title = @"Don’t Show Sidebar with Menu Bar",
    .detail = @"In full screen, keep a hidden sidebar hidden when you point at the top of the screen to see the menu bar. Pointing at the left edge still opens it. May need an update after some Dia releases.",
    .symbol = @"menubar.rectangle",
    .tint = @"systemTealColor",
    .section = @"Sidebar & Tab Bar",
    .install = NMInstall,
    .apply = NMApply,
    .verify = NMVerify,
};

#endif
