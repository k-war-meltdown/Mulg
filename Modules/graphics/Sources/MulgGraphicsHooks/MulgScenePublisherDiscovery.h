// Finds a custom Unity renderer's scene-scale publisher by what its code does, so a game update
// needs no new addresses. Everything a call or a read needs (functions, slots, field offsets,
// hotfix numbers) is taken from the installed game's own instructions. The search only reads code.
//
// The publisher divides the selected quality record's width and height by the engine screen's,
// with a square-root variant for narrow screens, and stores the result in the renderer settings:
//     settings.scale = clamp(min(record.width / screenWidth(), record.height / screenHeight()))
// Every part must be found, in exactly one function. Anything else is reported as unsupported.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { SceneMaxHops = 6, SceneMaxChecks = 12, SceneMaxPatches = 16, SceneMaxCalls = 48, SceneMaxWords = 700 };

/// A chain of pointer loads. It starts at a static slot, or at a function's result.
typedef struct {
    uint64_t root;
    int32_t offsets[SceneMaxHops];
    uint8_t hops;
    bool fromCall;
} ScenePath;

typedef struct { uint64_t slot; uint32_t flag; } SceneClassCheck;

typedef struct {
    uint64_t publish, settings, platform, quality, lower, width, height, hasPatch;
    ScenePath records;
    uint32_t count, items, recordWidth, scale;
    /// Classes the code initializes on first use, and pointers it treats as fatal when null.
    SceneClassCheck classes[SceneMaxChecks];
    ScenePath required[SceneMaxChecks];
    int32_t patches[SceneMaxPatches];
    /// The first classes are the publisher's own: the game has run it once they are initialized.
    uint8_t publisherClasses;
    uint8_t classCount, requiredCount, patchCount;
    /// Unity's own rendering-size request, its getter's state and its screen manager.
    uint64_t requestOutput, renderingSize, screenManager, outputState;
    uint32_t naturalOffset, requestedOffset, managerMethod;
} ScenePublisher;

typedef enum { SceneSearchNotFound, SceneSearchFound, SceneSearchAmbiguous } SceneSearchResult;

/// Code and strings of one image. `slide` turns an image address into a readable one.
typedef struct {
    uintptr_t slide;
    uint64_t text, textSize, strings, stringsSize;
    /// Sorted offsets of every function from `base`, from the image's own table.
    uint64_t base;
    const uint32_t *functions;
    size_t functionCount;
} SceneImage;

// MARK: - Reading one function

typedef enum { SceneNone, SceneConst, ScenePointer, SceneNumber } SceneKind;
typedef struct {
    ScenePath path;
    int64_t pending;     // Added to a pointer, not loaded yet. The value itself for SceneConst.
    int8_t indexedAt;    // The hop that goes through an array index, or -1.
    uint8_t kind;
} SceneValue;
typedef struct { SceneValue x[32], d[32]; } SceneRegisters;

typedef struct {
    SceneValue numerator, denominator;
} SceneQuotient;

typedef struct {
    uint64_t patchCall;
    int32_t patches[SceneMaxPatches];
    SceneClassCheck classes[SceneMaxChecks];
    ScenePath required[SceneMaxChecks];
    SceneQuotient quotients[4];
    uint64_t scaleOwner, comparedToThree, lessOne, comparedToZero;
    uint64_t lowerCall, comparedToFour; // The call made only for index 4, and where that test is.
    int32_t scaleOffset, countOffset;
    ScenePath countArray;
    /// Pointers the code handles when null. Nothing behind them is required either.
    ScenePath optional[SceneMaxChecks];
    uint8_t patchCount, classCount, requiredCount, optionalCount, quotientCount;
    uint8_t scaleStores, threes, lessOnes, zeros;
    bool overflow;
} SceneFunction;

static inline uint32_t scene_word(const SceneImage *image, uint64_t address) {
    uint32_t word;
    memcpy(&word, (const void *)(image->slide + (uintptr_t)address), sizeof word);
    return word;
}
static inline int64_t scene_signed(uint64_t value, unsigned bits) {
    uint64_t sign = UINT64_C(1) << (bits - 1);
    return (int64_t)((value ^ sign) - sign);
}
static inline bool scene_in_text(const SceneImage *image, uint64_t address) {
    return !(address & 3) && address >= image->text && address - image->text < image->textSize;
}
static inline bool scene_same_path(const ScenePath *a, const ScenePath *b) {
    return a->root == b->root && a->fromCall == b->fromCall && a->hops == b->hops &&
        !memcmp(a->offsets, b->offsets, a->hops * sizeof *a->offsets);
}
static inline bool scene_is_result(const SceneValue *value) {
    return value->kind == ScenePointer && value->path.fromCall && !value->path.hops && !value->pending;
}
static inline SceneValue scene_load(SceneValue base, int64_t offset, bool number) {
    SceneValue value = {.indexedAt = -1};
    if (base.kind == SceneConst) {
        value.path.root = (uint64_t)(base.pending + offset);
        value.kind = ScenePointer;
    } else if (base.kind == ScenePointer && base.path.hops < SceneMaxHops) {
        int64_t total = base.pending + offset;
        if (total < 0 || total > INT32_MAX) return value;
        value = base;
        value.pending = 0;
        value.path.offsets[value.path.hops++] = (int32_t)total;
    } else return value;
    if (number) value.kind = SceneNumber;
    return value;
}
static inline void scene_note_zero_test(SceneFunction *f, const SceneValue *value, bool fatal) {
    if (value->kind != ScenePointer || value->pending || value->indexedAt >= 0) return;
    // A null check on something the engine must have created first.
    if (value->path.fromCall || !value->path.hops) return;
    ScenePath *list = fatal ? f->required : f->optional;
    uint8_t *count = fatal ? &f->requiredCount : &f->optionalCount;
    for (unsigned i = 0; i < *count; i++) if (scene_same_path(&list[i], &value->path)) return;
    if (*count == SceneMaxChecks) { f->overflow = true; return; }
    list[(*count)++] = value->path;
}
static inline bool scene_same_value(const SceneValue *a, const SceneValue *b) {
    if (a->kind != b->kind) return false;
    return a->kind == SceneNone ||
        (a->pending == b->pending && a->indexedAt == b->indexedAt && scene_same_path(&a->path, &b->path));
}
/// Where two paths meet, only what both agree on is known.
static inline void scene_join(SceneRegisters *into, const SceneRegisters *other) {
    const SceneValue none = {.indexedAt = -1};
    for (unsigned i = 0; i < 32; i++) {
        if (!scene_same_value(&into->x[i], &other->x[i])) into->x[i] = none;
        if (!scene_same_value(&into->d[i], &other->d[i])) into->d[i] = none;
    }
}

/// The function that holds an address: its start, and where the next one begins.
static inline uint64_t scene_function(const SceneImage *image, uint64_t address, uint64_t *end) {
    size_t low = 0, high = image->functionCount;
    if (address < image->base) return 0;
    while (low < high) {
        size_t middle = low + (high - low) / 2;
        if (image->functions[middle] <= address - image->base) low = middle + 1; else high = middle;
    }
    if (!low) return 0;
    if (end) *end = low < image->functionCount ? image->base + image->functions[low] : image->text + image->textSize;
    return image->base + image->functions[low - 1];
}

static inline uint64_t scene_branch(uint64_t pc, uint32_t w) {
    return pc + (uint64_t)(scene_signed(w & 0x03ffffff, 26) * 4);
}
/// Through branch islands to the code itself. 0 when it leaves the image.
static inline uint64_t scene_body(const SceneImage *image, uint64_t address) {
    for (int step = 0; step < 6; step++) {
        if (!scene_in_text(image, address)) return 0;
        uint32_t w = scene_word(image, address);
        if ((w & 0xfc000000) != 0x14000000) return address;
        address = scene_branch(address, w);
    }
    return 0;
}
/// False only for a function without any way back to its caller, like a raised exception.
static inline bool scene_returns(const SceneImage *image, uint64_t address, int depth) {
    uint64_t start = scene_body(image, address), end = 0;
    if (!start || depth == 0 || scene_function(image, start, &end) != start) return true;
    if (end - start > SceneMaxWords * 4) return true;
    for (uint64_t pc = start; pc < end; pc += 4) {
        uint32_t w = scene_word(image, pc);
        if ((w & 0xfffffc1f) == 0xd65f0000 || (w & 0xfffffc1f) == 0xd61f0000 || w == 0xd65f0bff || w == 0xd65f0fff) return true;
        if ((w & 0xfc000000) != 0x14000000) continue;
        uint64_t target = scene_branch(pc, w);
        if ((target < start || target >= end) && scene_returns(image, target, depth - 1)) return true;
    }
    return false;
}
/// Whether the path taken for a null pointer only raises an error.
static inline bool scene_null_is_fatal(const SceneImage *image, uint64_t pc) {
    for (int step = 0; step < 6 && scene_in_text(image, pc); step++) {
        uint32_t w = scene_word(image, pc);
        if ((w & 0xffe0001f) == 0xd4200000) return true; // brk
        if ((w & 0xfc000000) == 0x94000000) return !scene_returns(image, scene_branch(pc, w), 6);
        if ((w & 0xfc000000) == 0x14000000) pc = scene_branch(pc, w);
        else if ((w & 0x1c000000) == 0x14000000) return false; // Any other branch.
        else pc += 4;
    }
    return false;
}

/// Whether a function uses a first argument: it reads x0 before writing it. Such a function
/// cannot be called without knowing what to pass.
static inline bool scene_takes_argument(const SceneImage *image, uint64_t address, int depth) {
    uint64_t start = scene_body(image, address), end = 0;
    if (!start || depth == 0 || scene_function(image, start, &end) != start) return true;
    if (end - start > SceneMaxWords * 4) return true;
    enum { Pending = 40 };
    uint64_t targets[Pending]; // Forward branches taken while x0 still holds the argument.
    unsigned count = 0;
    bool open = true;
    for (uint64_t pc = start; pc < end; pc += 4) {
        for (unsigned i = 0; i < count; i++) open |= targets[i] == pc;
        if (!open) continue;
        const uint32_t w = scene_word(image, pc), group = (w >> 25) & 15;
        const unsigned rd = w & 31, rn = (w >> 5) & 31, rm = (w >> 16) & 31, ra = (w >> 10) & 31;
        bool reads = false, writes = false, ends = false;
        uint64_t branch = 0;
        if ((group & 14) == 8) { // Immediate.
            unsigned kind = (w >> 23) & 7;
            if (kind > 1) {
                bool wide = kind == 5, insert = (w >> 29 & 3) == (wide ? 3 : 1);
                reads = (!wide && !rn) || ((wide || kind == 6) && insert && !rd) || (kind == 7 && !rm);
            }
            writes = !rd;
        } else if ((group & 14) == 10) { // Branches.
            if ((w & 0x7c000000) == 0x14000000) {
                branch = scene_branch(pc, w);
                bool call = w >> 31, outside = branch < start || branch >= end;
                if (call || outside) {
                    if (scene_takes_argument(image, branch, depth - 1)) return true;
                    branch = 0; writes = call;
                }
                ends = !call;
            } else if ((w & 0x7e000000) == 0x34000000) {
                reads = !rd; branch = pc + (uint64_t)(scene_signed((w >> 5) & 0x7ffff, 19) * 4);
            } else if ((w & 0x7e000000) == 0x36000000) {
                reads = !rd; branch = pc + (uint64_t)(scene_signed((w >> 5) & 0x3fff, 14) * 4);
            } else if ((w & 0xfe000000) == 0x54000000) {
                branch = pc + (uint64_t)(scene_signed((w >> 5) & 0x7ffff, 19) * 4);
            } else if ((w & 0xfe000000) == 0xd6000000) {
                if ((w & 0x00600000) != 0x00400000) return true; // An unknown callee may use it.
                ends = true;
            } else if ((w & 0xffe0001f) == 0xd4200000) ends = true;
            else if ((w & 0xfff00000) == 0xd5300000) writes = !rd; // mrs
        } else if ((group & 5) == 4) { // Loads and stores.
            bool vector = w & 0x04000000, literal = (w & 0x3b000000) == 0x18000000;
            bool pair = (w & 0x3a000000) == 0x28000000, single = (w & 0x3a000000) == 0x38000000;
            bool load = literal || (pair ? w & 0x00400000 : single ? (w >> 22) & 3 : false);
            reads = !literal && !rn;
            if (single && !(w & 0x01000000) && (w & 0x00200000)) reads |= !rm;
            if (!pair && !single && !literal) reads |= !rd || !rm || !ra; // Exclusive accesses.
            if (!vector && !load) reads |= !rd || (pair && !ra);
            writes = load && !vector && (!rd || (pair && !ra));
        } else if ((group & 7) == 5) { // Registers.
            bool one = (w & 0x5fe00000) == 0x5ac00000, compare = (w & 0x1fe00000) == 0x1a400000;
            reads = !rn || (!one && !(compare && (w & 0x800)) && !rm) || ((w & 0x1f000000) == 0x1b000000 && !ra);
            writes = !compare && !rd;
        } else if ((group & 7) == 7) { // Floating point: moves from and to general registers.
            unsigned form = (w >> 16) & 7;
            bool convert = (w & 0x5f20fc00) == 0x1e200000 || (w & 0x5f200000) == 0x1e000000;
            bool from = (convert && (form == 2 || form == 3 || form == 7)) ||
                (w & 0xbfe0fc00) == 0x0e000c00 || (w & 0xffe0fc00) == 0x4e001c00;
            reads = from && !rn;
            writes = !rd && ((convert && !from) || (w & 0xbfe0fc00) == 0x0e003c00 || (w & 0xbfe0fc00) == 0x0e002c00);
        } else return true; // Not an instruction this code was expected to hold.
        if (reads) return true;
        if (branch > pc && branch < end) {
            if (count == Pending) return true;
            targets[count++] = branch;
        }
        if (writes || ends) open = false;
    }
    return false;
}

/// Walks one function in address order, carrying state to forward branch targets. That is
/// enough for compiler output with cold tails.
static inline bool scene_read_function(const SceneImage *image, uint64_t start, SceneFunction *f) {
    memset(f, 0, sizeof *f);
    uint64_t limit = 0;
    if (scene_function(image, start, &limit) != start || limit - start > SceneMaxWords * 4) return false;
    enum { Pending = 40 };
    static _Thread_local SceneRegisters saved[Pending];
    uint64_t targets[Pending];
    unsigned targetCount = 0;
    SceneRegisters r;
    memset(&r, 0, sizeof r);
    bool reachable = true;
    for (uint64_t pc = start; pc < limit; pc += 4) {
        for (unsigned i = 0; i < targetCount; i++) if (targets[i] == pc) {
            if (reachable) scene_join(&r, &saved[i]); else r = saved[i];
            reachable = true;
            break; // One entry for each target.
        }
        for (unsigned i = 0; i < targetCount;) {
            if (targets[i] > pc) { i++; continue; }
            targetCount--;
            targets[i] = targets[targetCount]; saved[i] = saved[targetCount];
        }
        if (!reachable) continue;
        const uint32_t w = scene_word(image, pc);
        const unsigned rd = w & 31, rn = (w >> 5) & 31, rm = (w >> 16) & 31;
        const SceneValue none = {.indexedAt = -1};
        uint64_t branch = 0;
        bool ends = false;
        if ((w & 0x9f000000) == 0x90000000 || (w & 0x9f000000) == 0x10000000) { // adrp, adr
            int64_t immediate = scene_signed((((w >> 5) & 0x7ffff) << 2) | ((w >> 29) & 3), 21);
            SceneValue v = none; v.kind = SceneConst;
            v.pending = w >> 31 ? (int64_t)(pc & ~UINT64_C(4095)) + immediate * 4096 : (int64_t)pc + immediate;
            r.x[rd] = v;
        } else if ((w & 0x1f800000) == 0x11000000) { // add, sub immediate
            int64_t immediate = (int64_t)((w >> 10) & 0xfff) << (w & 0x00400000 ? 12 : 0);
            SceneValue source = r.x[rn];
            bool subtract = w & 0x40000000, flags = w & 0x20000000;
            if (flags && subtract && rd == 31) {
                if (immediate == 3 && scene_is_result(&source)) {
                    if (!f->threes || f->comparedToThree != source.path.root) f->threes++;
                    f->comparedToThree = source.path.root;
                }
                if (immediate == 4 && scene_is_result(&source)) f->comparedToFour = pc;
                if (!immediate && scene_is_result(&source)) {
                    if (!f->zeros || f->comparedToZero != source.path.root) f->zeros++;
                    f->comparedToZero = source.path.root;
                }
            } else {
                if (subtract && immediate == 1 && !(w >> 31) && scene_is_result(&source)) {
                    if (!f->lessOnes || f->lessOne != source.path.root) f->lessOnes++;
                    f->lessOne = source.path.root;
                }
                if ((w >> 31) && rn != 31 && (source.kind == SceneConst || source.kind == ScenePointer))
                    source.pending += subtract ? -immediate : immediate;
                else source = none;
                r.x[rd] = source;
            }
        } else if ((w & 0x1f800000) == 0x12800000) { // movn, movz, movk
            unsigned shift = ((w >> 21) & 3) * 16, form = (w >> 29) & 3;
            uint64_t immediate = (uint64_t)((w >> 5) & 0xffff) << shift;
            SceneValue v = none; v.kind = SceneConst;
            if (form == 2) v.pending = (int64_t)immediate;
            else if (form == 0) v.pending = w >> 31 ? (int64_t)~immediate : (int64_t)(uint32_t)~immediate;
            else if (r.x[rd].kind == SceneConst)
                v.pending = (int64_t)(((uint64_t)r.x[rd].pending & ~(UINT64_C(0xffff) << shift)) | immediate);
            else v.kind = SceneNone;
            r.x[rd] = v;
        } else if ((w & 0x7fe0ffe0) == 0x2a0003e0) { // mov register
            r.x[rd] = rm == 31 ? (SceneValue){.kind = SceneConst, .indexedAt = -1} : r.x[rm];
        } else if ((w & 0xffe00000) == 0x8b000000 || (w & 0xffe00000) == 0x8b200000) { // add shifted, extended
            SceneValue base = r.x[rn], other = r.x[rm];
            unsigned amount = w & 0x00200000 ? (w >> 10) & 7 : (w >> 10) & 63;
            if (base.kind == ScenePointer && other.kind != SceneConst && amount == 3 && base.indexedAt < 0) {
                base.indexedAt = (int8_t)base.path.hops;
                r.x[rd] = base;
            } else if ((base.kind == ScenePointer || base.kind == SceneConst) && other.kind == SceneConst && !amount) {
                base.pending += other.pending; r.x[rd] = base;
            } else r.x[rd] = none;
        } else if ((w & 0x7fe00000) == 0x6b000000 && rd == 31) { // cmp register
            const SceneValue *sides[] = {&r.x[rn], &r.x[rm]};
            for (int i = 0; i < 2; i++) if (sides[i]->kind == SceneNumber && sides[i]->indexedAt < 0 && sides[i]->path.hops) {
                f->countArray = sides[i]->path;
                f->countOffset = f->countArray.offsets[--f->countArray.hops];
            }
        } else if ((w & 0xbfc00000) == 0xb9400000) { // ldr w/x unsigned offset
            unsigned size = w >> 30;
            r.x[rd] = scene_load(r.x[rn], (int64_t)((w >> 10) & 0xfff) << size, size == 2);
        } else if ((w & 0xbfe00c00) == 0xb8400000) { // ldur w/x
            r.x[rd] = scene_load(r.x[rn], scene_signed((w >> 12) & 0x1ff, 9), !(w & 0x40000000));
        } else if ((w & 0xbfe00c00) == 0xb8600800) { // ldr w/x register offset
            SceneValue base = r.x[rn], index = r.x[rm];
            bool scaled = w & 0x1000, wide = w & 0x40000000;
            if (index.kind == SceneConst) r.x[rd] = scene_load(base, index.pending << (scaled ? (wide ? 3 : 2) : 0), !wide);
            else if (base.kind == ScenePointer && wide && scaled && base.indexedAt < 0) {
                base.indexedAt = (int8_t)base.path.hops;
                r.x[rd] = scene_load(base, 0, false);
            } else r.x[rd] = none;
        } else if ((w & 0x7fc00000) == 0x29400000) { // ldp w/x
            unsigned second = (w >> 10) & 31;
            bool wide = w >> 31;
            int64_t offset = scene_signed((w >> 15) & 0x7f, 7) * (wide ? 8 : 4);
            SceneValue base = r.x[rn];
            r.x[rd] = scene_load(base, offset, !wide);
            r.x[second] = scene_load(base, offset + (wide ? 8 : 4), !wide);
        } else if ((w & 0xffc00000) == 0x39400000) { // ldrb
            const SceneValue *base = &r.x[rn];
            if (base->kind == ScenePointer && !base->path.fromCall && !base->path.hops && base->pending >= 0) {
                // A class slot's initialized flag, tested by the next instruction.
                uint32_t next = scene_word(image, pc + 4);
                if ((next & 0x7e000000) == 0x34000000 && (next & 31) == rd) {
                    SceneClassCheck check = {base->path.root, (uint32_t)base->pending + ((w >> 10) & 0xfff)};
                    unsigned i = 0;
                    while (i < f->classCount && f->classes[i].slot != check.slot) i++;
                    if (i == SceneMaxChecks) f->overflow = true;
                    else if (i == f->classCount) f->classes[f->classCount++] = check;
                }
            }
            r.x[rd] = none;
        } else if ((w & 0xffc00000) == 0xbd400000) { // ldr s
            r.d[rd] = scene_load(r.x[rn], (int64_t)((w >> 10) & 0xfff) << 2, true);
        } else if ((w & 0xffc00000) == 0x2d400000) { // ldp s
            int64_t offset = scene_signed((w >> 15) & 0x7f, 7) * 4;
            r.d[(w >> 10) & 31] = scene_load(r.x[rn], offset + 4, true);
            r.d[rd] = scene_load(r.x[rn], offset, true);
        } else if ((w & 0xffc00000) == 0xbd000000) { // str s
            const SceneValue *base = &r.x[rn];
            if (base->kind == ScenePointer && base->path.fromCall && !base->path.hops && base->pending >= 0) {
                f->scaleStores++;
                f->scaleOwner = base->path.root;
                f->scaleOffset = (int32_t)(base->pending + (int64_t)(((w >> 10) & 0xfff) << 2));
            }
        } else if ((w & 0xfffffc00) == 0x1e220000) { // scvtf s, w
            r.d[rd] = r.x[rn];
        } else if ((w & 0xfffffc00) == 0x5e21d800 || (w & 0xfffffc00) == 0x1e204000) { // scvtf s, s; fmov s, s
            r.d[rd] = r.d[rn];
        } else if ((w & 0xfffffc00) == 0x1e270000) { // fmov s, w
            r.d[rd] = r.x[rn];
        } else if ((w & 0xbfe0fc00) == 0x0ea01c00 && rn == rm) { // mov v, v
            r.d[rd] = r.d[rn];
        } else if ((w & 0xffe0fc00) == 0x1e201800) { // fdiv s
            if (r.d[rn].kind == SceneNumber && scene_is_result(&r.d[rm])) {
                if (f->quotientCount == 4) f->overflow = true;
                else f->quotients[f->quotientCount++] = (SceneQuotient){r.d[rn], r.d[rm]};
            }
            r.d[rd] = none;
        } else if ((w & 0xfc000000) == 0x94000000) { // bl
            uint64_t target = scene_branch(pc, w);
            if (f->comparedToFour && pc - f->comparedToFour <= 12) { f->lowerCall = target; f->comparedToFour = 0; }
            SceneValue argument = r.x[0], result = none;
            uint32_t next = scene_word(image, pc + 4);
            // A hotfix test: a constant method number in, a branch on the answer out.
            bool tested = ((next & 0x7e000000) == 0x34000000 || (next & 0x7e000000) == 0x36000000) && !(next & 31);
            if (tested && argument.kind == SceneConst && argument.pending > 0 && argument.pending < 0x1000000 &&
                (!f->patchCall || f->patchCall == target)) {
                f->patchCall = target;
                if (f->patchCount == SceneMaxPatches) f->overflow = true;
                else f->patches[f->patchCount++] = (int32_t)argument.pending;
            }
            for (int i = 0; i < 18; i++) r.x[i] = none;
            r.x[30] = none;
            for (int i = 0; i < 32; i++) if (i < 8 || i > 15) r.d[i] = none;
            result.kind = ScenePointer; result.path.root = target; result.path.fromCall = true;
            r.x[0] = result;
        } else if ((w & 0x7e000000) == 0x34000000) { // cbz, cbnz
            branch = pc + (uint64_t)(scene_signed((w >> 5) & 0x7ffff, 19) * 4);
            if (w >> 31) scene_note_zero_test(f, &r.x[rd], scene_null_is_fatal(image, w & 0x01000000 ? pc + 4 : branch));
        } else if ((w & 0x7e000000) == 0x36000000) { // tbz, tbnz
            branch = pc + (uint64_t)(scene_signed((w >> 5) & 0x3fff, 14) * 4);
            if (!((w >> 19) & 31) && !(w >> 31) && scene_is_result(&r.x[rd]) && r.x[rd].path.root != f->patchCall) {
                if (!f->zeros || f->comparedToZero != r.x[rd].path.root) f->zeros++;
                f->comparedToZero = r.x[rd].path.root;
            }
        } else if ((w & 0x7fff0c10) == 0x7a440800) { // ccmp #4
            if (scene_is_result(&r.x[rn])) f->comparedToFour = pc;
        } else if ((w & 0xff000010) == 0x54000000) { // b.cond
            branch = pc + (uint64_t)(scene_signed((w >> 5) & 0x7ffff, 19) * 4);
        } else if ((w & 0xfc000000) == 0x14000000) { // b
            branch = pc + (uint64_t)(scene_signed(w & 0x03ffffff, 26) * 4);
            // A tail call leaves the function. A branch back stays inside it.
            if (branch < start || branch >= limit) branch = 0;
            ends = true;
        } else if ((w & 0xfffffc1f) == 0xd65f0000 || (w & 0xfffffc1f) == 0xd61f0000 || (w & 0xffe0001f) == 0xd4200000) {
            ends = true; // ret, br, brk
        } else if ((w & 0x3b000000) == 0x39000000 || (w & 0x3b000000) == 0x38000000 ||
                   (w & 0x3a000000) == 0x28000000) { // Other loads and stores.
            bool vector = w & 0x04000000, pair = (w & 0x3a000000) == 0x28000000;
            bool load = pair ? w & 0x00400000 : (w >> 22) & 3;
            if (load) {
                SceneValue *file = vector ? r.d : r.x;
                file[rd] = none;
                if (pair) file[(w >> 10) & 31] = none;
            }
        } else if ((w & 0x0e000000) == 0x0e000000) { // Other floating point.
            r.d[rd] = none;
            if ((w & 0x5f20fc00) == 0x1e200000) r.x[rd] = none; // Conversions to a general register.
        } else r.x[rd] = none;
        r.x[31] = none;
        if (branch > pc && branch < limit) {
            bool known = false;
            for (unsigned i = 0; i < targetCount; i++) if (targets[i] == branch) { scene_join(&saved[i], &r); known = true; }
            if (!known) {
                if (targetCount == Pending) return false;
                targets[targetCount] = branch; saved[targetCount++] = r;
            }
        }
        if (ends) reachable = false;
    }
    for (unsigned i = 0; i < f->requiredCount;) {
        bool behind = false;
        for (unsigned j = 0; j < f->optionalCount; j++) {
            ScenePath head = f->required[i];
            if (head.hops <= f->optional[j].hops) continue;
            head.hops = f->optional[j].hops;
            behind |= scene_same_path(&head, &f->optional[j]);
        }
        if (behind) f->required[i] = f->required[--f->requiredCount]; else i++;
    }
    return !f->overflow;
}


// MARK: - The publisher

static inline bool scene_merge(ScenePublisher *p, const SceneFunction *f) {
    if (f->patchCall && f->patchCall == p->hasPatch) for (unsigned i = 0; i < f->patchCount; i++) {
        unsigned j = 0;
        while (j < p->patchCount && p->patches[j] != f->patches[i]) j++;
        if (j == SceneMaxPatches) return false;
        if (j == p->patchCount) p->patches[p->patchCount++] = f->patches[i];
    }
    for (unsigned i = 0; i < f->classCount; i++) {
        unsigned j = 0;
        while (j < p->classCount && p->classes[j].slot != f->classes[i].slot) j++;
        if (j == SceneMaxChecks) return false;
        if (j == p->classCount) p->classes[p->classCount++] = f->classes[i];
    }
    for (unsigned i = 0; i < f->requiredCount; i++) {
        unsigned j = 0;
        while (j < p->requiredCount && !scene_same_path(&p->required[j], &f->required[i])) j++;
        if (j == SceneMaxChecks) return false;
        if (j == p->requiredCount) p->required[p->requiredCount++] = f->required[i];
    }
    return true;
}

static inline bool scene_match_publisher(const SceneImage *image, uint64_t start, ScenePublisher *p) {
    SceneFunction f;
    if (!scene_read_function(image, start, &f)) return false;
    if (f.quotientCount != 2 || f.scaleStores != 1 || f.threes != 1 || f.lessOnes != 1) return false;
    // The device rule for index 4 must be understood when there is one.
    if (!f.lowerCall && (f.comparedToFour || f.zeros)) return false;
    const SceneValue *a = &f.quotients[0].numerator, *b = &f.quotients[1].numerator;
    unsigned last = a->path.hops - 1u;
    if (a->path.hops < 3 || a->path.hops != b->path.hops || a->indexedAt < 1 || a->indexedAt != b->indexedAt ||
        a->indexedAt != (int)last - 1 || a->path.root != b->path.root || a->path.fromCall != b->path.fromCall ||
        memcmp(a->path.offsets, b->path.offsets, last * sizeof *a->path.offsets)) return false;
    int32_t first = a->path.offsets[last], second = b->path.offsets[last];
    if (first - second != 4 && second - first != 4) return false;
    memset(p, 0, sizeof *p);
    bool ordered = first < second;
    p->recordWidth = (uint32_t)(ordered ? first : second);
    p->width = f.quotients[ordered ? 0 : 1].denominator.path.root;
    p->height = f.quotients[ordered ? 1 : 0].denominator.path.root;
    p->records = a->path;
    p->records.hops = (uint8_t)a->indexedAt;
    p->items = (uint32_t)a->path.offsets[a->indexedAt];
    // The bounds check names the array's length field.
    if (!scene_same_path(&p->records, &f.countArray)) return false;
    p->count = (uint32_t)f.countOffset;
    p->publish = start;
    p->settings = f.scaleOwner; p->scale = (uint32_t)f.scaleOffset;
    p->platform = f.comparedToThree; p->quality = f.lessOne;
    p->lower = f.lowerCall;
    p->hasPatch = f.patchCall;
    const uint64_t roles[] = {p->settings, p->platform, p->quality, p->width, p->height, p->lower};
    for (unsigned i = 0; i < 6; i++) {
        if (i == 5 && !roles[i]) break;
        if (!scene_in_text(image, roles[i])) return false;
        for (unsigned j = 0; j < i; j++) if (roles[i] == roles[j]) return false;
    }
    if (p->scale < 16 || p->recordWidth < 16 || p->items <= p->count) return false;
    if (!scene_merge(p, &f)) return false;
    p->publisherClasses = p->classCount;
    if (scene_takes_argument(image, start, 6)) return false;
    // The getters have their own preconditions. A getter too unusual to read is not called.
    for (unsigned i = 0; i < 6; i++) {
        if (!roles[i]) continue;
        SceneFunction getter;
        uint64_t body = scene_body(image, roles[i]);
        if (!body || scene_takes_argument(image, body, 6)) return false;
        if (!scene_read_function(image, body, &getter) || !scene_merge(p, &getter)) return false;
    }
    return true;
}

// MARK: - Unity's rendering-size request

static inline uint64_t scene_find_string(const SceneImage *image, const char *text) {
    size_t length = strlen(text);
    if (image->stringsSize < length) return 0;
    const char *base = (const char *)(image->slide + (uintptr_t)image->strings);
    const char *found = memmem(base, (size_t)image->stringsSize, text, length);
    return found ? image->strings + (uint64_t)(found - base) : 0;
}

/// `if (requested > 0) size = requested; else size = natural` for both sides, and nothing else.
static inline bool scene_match_rendering_size(const SceneImage *image, uint64_t start, ScenePublisher *p) {
    SceneValue x[32];
    int32_t selected[2][2];
    uint64_t base = 0;
    unsigned stores = 0;
    memset(x, 0, sizeof x);
    for (uint64_t pc = start; pc < start + 24 * 4 && scene_in_text(image, pc); pc += 4) {
        uint32_t w = scene_word(image, pc);
        unsigned rd = w & 31, rn = (w >> 5) & 31, rm = (w >> 16) & 31;
        if (w == 0xd65f03c0) break;
        if ((w & 0x9f000000) == 0x90000000) {
            x[rd] = (SceneValue){.kind = SceneConst, .pending = (int64_t)(pc & ~UINT64_C(4095)) +
                scene_signed((((w >> 5) & 0x7ffff) << 2) | ((w >> 29) & 3), 21) * 4096};
        } else if ((w & 0xff800000) == 0x91000000 && x[rn].kind == SceneConst) {
            SceneValue v = x[rn];
            v.pending += (int64_t)((w >> 10) & 0xfff) << (w & 0x00400000 ? 12 : 0);
            x[rd] = v;
        } else if ((w & 0xffc00000) == 0xb9400000 && x[rn].kind == SceneConst) {
            x[rd] = (SceneValue){.kind = SceneNumber, .pending = x[rn].pending + (int64_t)(((w >> 10) & 0xfff) << 2)};
        } else if ((w & 0xfffffc1f) == 0x7100001f) { // cmp w, #0
        } else if ((w & 0xffe0fc00) == 0x1a80c000 && x[rn].kind == SceneNumber && x[rm].kind == SceneNumber) { // csel gt
            SceneValue v = {.kind = ScenePointer};
            v.path.root = (uint64_t)x[rn].pending; v.pending = x[rm].pending;
            x[rd] = v;
        } else if ((w & 0xfffffc00) == 0xb9000000 && rn < 2 && x[rd].kind == ScenePointer && stores < 2 && rn == stores) {
            if (!base) base = MIN((uint64_t)x[rd].pending, x[rd].path.root) & ~UINT64_C(15);
            selected[stores][0] = (int32_t)(x[rd].path.root - base);
            selected[stores][1] = (int32_t)((uint64_t)x[rd].pending - base);
            stores++;
        } else return false;
    }
    if (stores != 2 || selected[1][0] != selected[0][0] + 4 || selected[1][1] != selected[0][1] + 4) return false;
    if (selected[0][0] < 0 || selected[0][1] < 0 || selected[0][0] > 256 || selected[0][1] > 256) return false;
    p->renderingSize = start; p->outputState = base;
    p->requestedOffset = (uint32_t)selected[0][0]; p->naturalOffset = (uint32_t)selected[0][1];
    return true;
}

/// Unity logs this text right before it hands the size to its screen manager.
static inline bool scene_match_output(const SceneImage *image, uint64_t reference, ScenePublisher *p) {
    uint64_t after = 0, start = scene_function(image, reference, &after);
    if (!start || after - start > 64 * 4) return false;
    uint64_t manager = 0, end = 0;
    uint32_t method = 0;
    unsigned calls = 0;
    for (uint64_t pc = start; pc < after; pc += 4) {
        uint32_t w = scene_word(image, pc);
        if ((w & 0xfc000000) == 0x94000000) {
            manager = pc + (uint64_t)(scene_signed(w & 0x03ffffff, 26) * 4);
            method = 0; calls++;
        } else if (manager && (w & 0xffc003e0) == 0xf9400000) { // ldr xTable, [x0]
            uint32_t table = w & 31;
            for (int i = 1; i < 6 && !method; i++) {
                uint32_t next = scene_word(image, pc + (uint64_t)i * 4);
                if ((next & 0xffc003e0) == (0xf9400000 | table << 5)) method = ((next >> 10) & 0xfff) * 8;
            }
        } else if ((w & 0xfffffc1f) == 0xd61f0000 || w == 0xd65f03c0) { end = pc + 4; break; }
    }
    if (calls < 2 || !method || !end || !scene_in_text(image, manager)) return false;
    // The manager getter is a plain load: safe to call at any time.
    uint32_t page = scene_word(image, manager), load = scene_word(image, manager + 4);
    if ((page & 0x9f000000) != 0x90000000 || (load & 0xffc0001f) != 0xf9400000 ||
        ((load >> 5) & 31) != (page & 31) || scene_word(image, manager + 8) != 0xd65f03c0) return false;
    unsigned found = 0;
    ScenePublisher match = *p;
    for (uint64_t pc = end; pc < end + 1024 * 4 && scene_in_text(image, pc); pc += 4) {
        if ((scene_word(image, pc) & 0x9f000000) == 0x90000000 && scene_match_rendering_size(image, pc, &match)) { found++; break; }
    }
    if (!found) return false;
    match.requestOutput = start; match.screenManager = manager; match.managerMethod = method;
    *p = match;
    return true;
}

// MARK: - Search

static inline SceneSearchResult scene_search_functions(const SceneImage *image, ScenePublisher *result) {
    ScenePublisher found = {0};
    bool haveScene = false, haveOutput = false;
    uint64_t text = scene_find_string(image, "Requesting Resolution: %ux%u\n");
    if (!text) return SceneSearchNotFound;
    ScenePublisher output = {0};
    const uint32_t *words = (const uint32_t *)(image->slide + (uintptr_t)image->text);
    for (uint64_t i = 0; i + 1 < image->textSize / 4; i++) {
        uint32_t w = words[i];
        uint64_t pc = image->text + i * 4;
        if ((w & 0xfffffc00) == 0x1e21c000) { // fsqrt s, s
            uint64_t start = scene_function(image, pc, NULL);
            ScenePublisher candidate;
            if (!start || (haveScene && start == found.publish) || !scene_match_publisher(image, start, &candidate)) continue;
            if (haveScene) return SceneSearchAmbiguous;
            found = candidate; haveScene = true;
        } else if (!haveOutput && ((w & 0x9f000000) == 0x90000000 || (w & 0x9f000000) == 0x10000000)) {
            int64_t immediate = scene_signed((((w >> 5) & 0x7ffff) << 2) | ((w >> 29) & 3), 21);
            uint64_t address;
            if (w >> 31) {
                address = (pc & ~UINT64_C(4095)) + (uint64_t)(immediate * 4096);
                if (address != (text & ~UINT64_C(4095))) continue;
                uint32_t next = words[i + 1];
                if ((next & 0xffc00000) != 0x91000000 || ((next >> 5) & 31) != (w & 31)) continue;
                address += (next >> 10) & 0xfff;
            } else address = pc + (uint64_t)immediate;
            if (address == text) haveOutput = scene_match_output(image, pc, &output);
        }
    }
    if (!haveScene || !haveOutput) return SceneSearchNotFound;
    found.requestOutput = output.requestOutput; found.renderingSize = output.renderingSize;
    found.screenManager = output.screenManager; found.outputState = output.outputState;
    found.naturalOffset = output.naturalOffset; found.requestedOffset = output.requestedOffset;
    found.managerMethod = output.managerMethod;
    *result = found;
    return SceneSearchFound;
}

/// `starts` is the image's LC_FUNCTION_STARTS data: ULEB128 distances from `base`.
static inline SceneSearchResult scene_search(SceneImage image, const uint8_t *starts, size_t size, ScenePublisher *result) {
    uint32_t *functions = malloc((size + 1) * sizeof *functions); // At least one byte each.
    if (!functions) return SceneSearchNotFound;
    size_t count = 0;
    uint64_t offset = 0;
    for (size_t i = 0; i < size && starts[i];) {
        uint64_t delta = 0;
        unsigned shift = 0;
        do { delta |= (uint64_t)(starts[i] & 0x7f) << shift; shift += 7; } while ((starts[i++] & 0x80) && i < size && shift < 35);
        offset += delta;
        if (offset > UINT32_MAX) break;
        functions[count++] = (uint32_t)offset;
    }
    image.functions = functions;
    image.functionCount = count;
    SceneSearchResult found = scene_search_functions(&image, result);
    free(functions);
    return found;
}
