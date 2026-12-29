/* Lean's own runtime on the system's allocator.
 *
 * Lean 4.35.0 has mimalloc in one member of libleanrt.a (mimalloc.cpp.o). This file defines what
 * the rest of the runtime and the compiled programs take from that member, so that the linker
 * leaves the member out: everything else is Lean's as it ships. The size of a small object stays
 * in its header, as with mimalloc; lungo's runtime keeps it in a word before the object. */
#include <stddef.h>
#include <stdint.h>

/* leanc brings no C library headers. */
void *malloc(size_t size);
void free(void *p);

/* What the runtime keeps for each thread: its heartbeats, and the heap this file does not have. */
__thread uint64_t lean_g_tls[2];

void lean_internal_panic_out_of_memory(void);

void lean_mi_theap_cache_init(void) {}

void *mi_malloc(size_t size) { return malloc(size); }
void mi_free(void *p) { free(p); }
void mi_free_size(void *p, size_t size) { (void)size; free(p); }

void *mi_new_n(size_t count, size_t size) {
    size_t bytes;
    if (__builtin_mul_overflow(count, size, &bytes)) lean_internal_panic_out_of_memory();
    void *p = malloc(bytes);
    if (!p) lean_internal_panic_out_of_memory();
    return p;
}

void *lean_alloc_small_object_core(unsigned size) {
    lean_g_tls[0]++;
    char *p = malloc(size);
    if (!p) lean_internal_panic_out_of_memory();
    *(uint64_t *)p = 0;
    *(uint16_t *)(p + 4) = (uint16_t)size;
    return p;
}
