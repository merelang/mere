#define _GNU_SOURCE 1
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define main generated_main
#include "runtime.c"
#undef main

static void require(int ok, const char *message) {
  if (!ok) { fprintf(stderr, "%s\n", message); abort(); }
}
static void bounds(__lang_region *r, void *p, size_t n) {
  __lang_region_block *b = r->blocks;
  while (b && !((uintptr_t)p >= (uintptr_t)(b + 1) &&
         (uintptr_t)p < (uintptr_t)(b + 1) + b->pad)) b = b->prev;
  require(b != NULL, "missing allocation block");
  for (size_t i = 0; i < n; i += 8)
    require(__lang_blk_allocation_end(b, (uintptr_t)p + i) == (uintptr_t)p + n,
            "allocation boundary differs from oracle");
}
static void scanner(void) {
  __lang_region r;
  __lang_region_init(&r, 4096);
  uintptr_t *first = __lang_region_alloc(&r, 8);
  uintptr_t *neighbor = __lang_region_alloc(&r, 8);
  uintptr_t *live = __lang_region_alloc(&r, 16);
  *first = (uintptr_t)live | 3; /* Tagged graph edge remains a root. */
  *neighbor = 1234567;
  live[0] = 1234568; live[1] = 1234569;
  __lang_span span = {(uintptr_t)r.base, (uintptr_t)r.base + r.cap, r.blocks};
  __lang_scan st = {0};
  st.sp = &span; st.nsp = 1; st.lo = 1234567; st.hi = 1234570;
  st.capseen = st.capfound = 16;
  st.seen = calloc(16, sizeof(*st.seen)); st.seen_d = calloc(16, sizeof(*st.seen_d));
  st.found = calloc(16, sizeof(*st.found));
  uintptr_t root = (uintptr_t)first;
  __lang_scan_words(&st, &root, &root + 1, 0);
  while (st.nwork) {
    size_t at = --st.nwork;
    uintptr_t a = st.work[3*at], e = st.work[3*at+1];
    int hops = st.work[3*at+2];
    __lang_scan_words(&st, (uintptr_t*)a, (uintptr_t*)e, hops);
  }
  int seen[3] = {0};
  for (size_t i = 0; i < st.capfound; i++)
    if (st.found[i]) seen[st.found[i] - 1 - st.lo] = 1;
  require(!seen[0], "scanner crossed into adjacent allocation");
  require(seen[1] && seen[2], "scanner lost explicit tagged graph edge");
  free(st.seen); free(st.seen_d); free(st.found); free(st.work);
  __lang_region_free(&r);
}
static void allocations(void) {
  __lang_region r;
  __lang_region_init(&r, 65536);
  void *p[900]; size_t sizes[900];
  for (size_t i = 0; i < 900; i++) {
    sizes[i] = (i % 7 + 1) * 8;
    p[i] = __lang_region_alloc_aligned(&r, sizes[i], i % 2 ? 16 : 8);
    memset(p[i], 0, sizes[i]);
  }
  for (size_t i = 0; i < 900; i++) bounds(&r, p[i], sizes[i]);
  void *tail = __lang_region_alloc(&r, 1024);
  tail = __lang_region_grow(&r, tail, 1024, 16);
  void *discard = __lang_region_alloc(&r, 512);
  (void)discard;
  /* Rewind via ordinary region lifecycle, never retain historical starts. */
  __lang_region_free(&r);
  __lang_region_init(&r, 128);
  tail = __lang_region_alloc(&r, 32);
  tail = __lang_region_grow(&r, tail, 32, 64); bounds(&r, tail, 64);
  tail = __lang_region_grow(&r, tail, 64, 16); bounds(&r, tail, 16);
  tail = __lang_region_grow(&r, tail, 16, 80); bounds(&r, tail, 80);
  void *big = __lang_region_alloc(&r, 4096);
  memset(big, 0x5a, 4096);
  big = __lang_region_grow(&r, big, 4096, 8192);
  bounds(&r, big, 8192);
  require(((unsigned char*)big)[4095] == 0x5a, "growth lost payload");
  big = __lang_region_grow(&r, big, 8192, 2048); bounds(&r, big, 2048);
  __lang_region t; __lang_region_init(&t, 128);
  __lang_region_adopt(&t, &r);
  bounds(&t, tail, 80); bounds(&t, big, 2048);
  __lang_region_free(&r); __lang_region_free(&t);
  require(__lang_blk_total(SIZE_MAX) == 0 && __lang_blk_total(SIZE_MAX-8) == 0,
          "metadata size overflow");
  require(__lang_blk_scan_bytes(1 << 20) < (1 << 20) * 18 / 1000,
          "metadata exceeded capacity bound");
}
static void reused(void) {
  __lang_region *r = __lang_region_block_acquire("bounds test");
  for (int i = 0; i < 200; i++) __lang_region_alloc(r, 8);
  __lang_region_block_release(r);
  r = __lang_region_block_acquire("bounds test reuse");
  void *p = __lang_region_alloc(r, 4096);
  bounds(r, p, 4096);
  __lang_region_block_release(r);
  while (__lang_region_cache_n) {
    r = __lang_region_cache[--__lang_region_cache_n];
    __lang_region_free(r); free(r);
  }
}
static void recycled_containers(void) {
  __lang_region home; __lang_region_init(&home, 4096);
  mere_vec_int *v = mere_vec_int_new(&home);
  mere_vec_int_compact(v);
  __lang_region *arena = v->region;
  for (int round = 0; round < 4; round++) {
    for (int i = 0; i < 90; i++) mere_vec_int_push(v, i);
    mere_vec_int_recycle(v);
    require(v->region == arena, "Vec seed was not reused");
    void *p = __lang_region_alloc(arena, 1024);
    bounds(arena, p, 1024);
  }
  mere_map_str_Vec_int *m = mere_map_str_Vec_int_new(&home);
  mere_map_str_Vec_int_compact(m);
  arena = m->region;
  for (int round = 0; round < 4; round++) {
    __lang_region_alloc(arena, 8); __lang_region_alloc(arena, 16);
    mere_map_str_Vec_int_recycle(m);
    require(m->region == arena, "Map seed was not reused");
    void *p = __lang_region_alloc(arena, 1024);
    bounds(arena, p, 1024);
  }
  __lang_region_free(&home);
}
static __lang_region_block *shared_block;
static size_t published;
static void *append_boundaries(void *unused) {
  (void)unused;
  for (size_t i = 0; i < 4096; i++) {
    __lang_blk_scan_start(shared_block, i * 8);
    __lang_blk_scan_commit(shared_block, (i + 1) * 8);
    __atomic_store_n(&published, i + 1, __ATOMIC_RELEASE);
  }
  return NULL;
}
static void shared(void) {
  /* Exercise the publication protocol independently of the existing span
     snapshot and payload synchronization, with one serialized arena writer. */
  shared_block = calloc(1, __lang_blk_total(65536));
  shared_block->pad = 65536; shared_block->dflt = 1;
  __lang_blk_scan_reset(shared_block);
  pthread_t thread; require(!pthread_create(&thread, NULL, append_boundaries, NULL), "thread create");
  size_t n;
  do {
    n = __atomic_load_n(&published, __ATOMIC_ACQUIRE);
    for (size_t i = 0; i + 1 < n; i++)
      require(__lang_blk_allocation_end(shared_block, (uintptr_t)(shared_block+1) + i*8) ==
              (uintptr_t)(shared_block+1) + (i+1)*8, "shared boundary publication");
  } while (n < 4096);
  require(!pthread_join(thread, NULL), "thread join");
  free(shared_block);
}
int main(void) {
  scanner(); allocations(); reused(); recycled_containers(); shared();
  puts("allocation bounds contracts passed");
  return 0;
}
