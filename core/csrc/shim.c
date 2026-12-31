#include <eb/eb.h>
#include <eb/text.h>
#include <eb/font.h>
#include <eb/error.h>
#include <iconv.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

typedef struct {
    EB_Book book;
    EB_Hookset hookset;
    int selected;
    EB_Hit hits[256];
    int hit_count;
} Handle;

static int library_ready = 0;

static EB_Error_Code hook_gaiji(EB_Book *book, EB_Appendix *appendix,
                                void *container, EB_Hook_Code code,
                                int argc, const unsigned int *argv) {
    char buff[64];
    int wide = (code == EB_HOOK_WIDE_FONT) ? 1 : 0;
    unsigned int ch = (argc > 0 && argv != NULL) ? argv[0] : 0;
    (void)appendix; (void)container;

    snprintf(buff, sizeof(buff), "[[G:%d:%u]]", wide, ch);
    eb_write_text_string(book, buff);  /* ASCII marker, EUC-JP safe */
    /* Never abort text reading because of a glyph hook. */
    return EB_SUCCESS;
}

static EB_Error_Code hook_ref(EB_Book *book, EB_Appendix *appendix,
                              void *container, EB_Hook_Code code,
                              int argc, const unsigned int *argv) {
    (void)appendix; (void)container; (void)argc; (void)argv;
    if (code == EB_HOOK_BEGIN_REFERENCE)
        eb_write_text_string(book, "[[R:");
    else if (code == EB_HOOK_END_REFERENCE)
        eb_write_text_string(book, "]]");
    /* Never abort text reading because of a reference hook. */
    return EB_SUCCESS;
}

static const EB_Hook gaiji_hooks[] = {
    {EB_HOOK_NARROW_FONT, hook_gaiji},
    {EB_HOOK_WIDE_FONT, hook_gaiji},
    {EB_HOOK_BEGIN_REFERENCE, hook_ref},
    {EB_HOOK_END_REFERENCE, hook_ref},
    {EB_HOOK_NULL, NULL}
};


int dict_init(void) {
    if (!library_ready) {
        if (eb_initialize_library() != EB_SUCCESS) return -1;
        library_ready = 1;
    }
    return 0;
}

static void convert_using(iconv_t cd,
                          const char *in, size_t inlen, char *out, int outsz) {
    if (outsz <= 0) return;
    out[0] = 0;
    if (cd == (iconv_t)-1) return;
    /* Reset the conversion state between independent strings. */
    iconv(cd, NULL, NULL, NULL, NULL);
    char *ip = (char *)in;
    size_t ileft = inlen;
    char *op = out;
    size_t oleft = (size_t)outsz - 1;
    iconv(cd, &ip, &ileft, &op, &oleft);
    *op = 0;
}

static void convert(const char *from, const char *to,
                    const char *in, size_t inlen, char *out, int outsz) {
    if (outsz <= 0) return;
    out[0] = 0;
    iconv_t cd = iconv_open(to, from);
    if (cd == (iconv_t)-1) return;
    convert_using(cd, in, inlen, out, outsz);
    iconv_close(cd);
}

void *book_open(const char *path) {
    Handle *h = calloc(1, sizeof(Handle));
    if (!h) return NULL;
    eb_initialize_book(&h->book);
    eb_initialize_hookset(&h->hookset);
    eb_set_hooks(&h->hookset, gaiji_hooks);
    if (eb_bind(&h->book, path) != EB_SUCCESS) {
        free(h);
        return NULL;
    }
    eb_load_all_subbooks(&h->book);
    return h;
}

int book_subbook_count(void *vh) {
    Handle *h = vh;
    EB_Subbook_Code list[EB_MAX_SUBBOOKS];
    int count = 0;
    if (eb_subbook_list(&h->book, list, &count) != EB_SUCCESS) return -1;
    return count;
}

int book_subbook_title(void *vh, int idx, char *out, int outsz) {
    Handle *h = vh;
    EB_Subbook_Code list[EB_MAX_SUBBOOKS];
    int count = 0;
    if (eb_subbook_list(&h->book, list, &count) != EB_SUCCESS) return -1;
    if (idx < 0 || idx >= count) return -1;
    char title[EB_MAX_TITLE_LENGTH + 1];
    if (eb_subbook_title2(&h->book, list[idx], title) != EB_SUCCESS) return -1;
    convert("EUC-JP", "UTF-8", title, strlen(title), out, outsz);
    return 0;
}

int book_select(void *vh, int idx) {
    Handle *h = vh;
    EB_Subbook_Code list[EB_MAX_SUBBOOKS];
    int count = 0;
    if (eb_subbook_list(&h->book, list, &count) != EB_SUCCESS) return -1;
    if (idx < 0 || idx >= count) return -1;
    if (eb_set_subbook(&h->book, list[idx]) != EB_SUCCESS) return -1;
    h->selected = 1;
    return 0;
}

int book_search(void *vh, int method, const char *utf8_word, int max) {
    Handle *h = vh;
    if (!h->selected) return -1;
    char word[1024];
    convert("UTF-8", "EUC-JP", utf8_word, strlen(utf8_word), word, sizeof(word));
    if (word[0] == 0) return -2;
    EB_Error_Code e;
    const char *kw[2] = { word, NULL };
    switch (method) {
        case 0: e = eb_search_word(&h->book, word); break;
        case 1: e = eb_search_endword(&h->book, word); break;
        case 2: e = eb_search_exactword(&h->book, word); break;
        case 3: e = eb_search_cross(&h->book, kw); break;     /* クロスワード検索 */
        case 4: e = eb_search_keyword(&h->book, kw); break;   /* 条件検索（本文キーワード） */
        default: return -3;
    }
    if (e != EB_SUCCESS) return -4;
    if (max > 256) max = 256;
    if (eb_hit_list(&h->book, max, h->hits, &h->hit_count) != EB_SUCCESS) return -5;
    return h->hit_count;
}

int book_hit_heading(void *vh, int i, char *out, int outsz) {
    Handle *h = vh;
    if (i < 0 || i >= h->hit_count) return -1;
    char buf[8192];
    ssize_t len = 0;
    if (eb_seek_text(&h->book, &h->hits[i].heading) != EB_SUCCESS) return -1;
    if (eb_read_heading(&h->book, NULL, &h->hookset, NULL, sizeof(buf), buf, &len) != EB_SUCCESS) return -1;
    convert("EUC-JP", "UTF-8", buf, (size_t)len, out, outsz);
    return 0;
}

int book_hit_text(void *vh, int i, char *out, int outsz) {
    Handle *h = vh;
    if (i < 0 || i >= h->hit_count) return -1;
    char buf[131072];
    ssize_t len = 0;
    if (eb_seek_text(&h->book, &h->hits[i].text) != EB_SUCCESS) return -1;
    if (eb_read_text(&h->book, NULL, &h->hookset, NULL, sizeof(buf), buf, &len) != EB_SUCCESS) return -1;
    convert("EUC-JP", "UTF-8", buf, (size_t)len, out, outsz);
    return 0;
}


typedef int (*eb_entry_cb)(void *ctx, const char *heading, const char *text);

typedef struct {
    EB_Position text;
    EB_Position heading;
} Entry_Pos;

typedef struct {
    uint64_t *keys;
    int *vals;
    size_t cap;
    size_t used;
    Entry_Pos *entries;
    size_t entry_count;
    size_t entry_cap;
} Pos_Map;

static uint64_t pos_key(EB_Position p) {
    return ((uint64_t)(uint32_t)p.page << 32) | (uint64_t)(uint32_t)p.offset;
}

static size_t hash_u64(uint64_t x) {
    x ^= x >> 33;
    x *= 0xff51afd7ed558ccdULL;
    x ^= x >> 33;
    x *= 0xc4ceb9fe1a85ec53ULL;
    x ^= x >> 33;
    return (size_t)x;
}

static void pos_map_free(Pos_Map *m) {
    free(m->keys);
    free(m->vals);
    free(m->entries);
    m->keys = NULL;
    m->vals = NULL;
    m->entries = NULL;
    m->cap = m->used = 0;
    m->entry_count = m->entry_cap = 0;
}

static int pos_map_init(Pos_Map *m, size_t cap) {
    memset(m, 0, sizeof(*m));
    m->keys = calloc(cap, sizeof(uint64_t));
    m->vals = malloc(cap * sizeof(int));
    if (!m->keys || !m->vals) {
        pos_map_free(m);
        return -1;
    }
    for (size_t i = 0; i < cap; i++) m->vals[i] = -1;
    m->cap = cap;
    return 0;
}

static int pos_map_rehash(Pos_Map *m, size_t newcap) {
    uint64_t *keys = calloc(newcap, sizeof(uint64_t));
    int *vals = malloc(newcap * sizeof(int));
    if (!keys || !vals) {
        free(keys);
        free(vals);
        return -1;
    }
    for (size_t i = 0; i < newcap; i++) vals[i] = -1;
    size_t mask = newcap - 1;
    for (size_t i = 0; i < m->cap; i++) {
        if (m->vals[i] < 0) continue;
        uint64_t k = m->keys[i];
        size_t slot = hash_u64(k) & mask;
        while (vals[slot] >= 0) slot = (slot + 1) & mask;
        keys[slot] = k;
        vals[slot] = m->vals[i];
    }
    free(m->keys);
    free(m->vals);
    m->keys = keys;
    m->vals = vals;
    m->cap = newcap;
    return 0;
}

/* Returns 1 if added, 0 if duplicate, -1 on allocation failure. */
static int pos_map_add(Pos_Map *m, EB_Position text, EB_Position heading) {
    if ((m->used + 1) * 10 >= m->cap * 7) {
        if (pos_map_rehash(m, m->cap * 2) != 0) return -1;
    }
    uint64_t k = pos_key(text);
    size_t mask = m->cap - 1;
    size_t slot = hash_u64(k) & mask;
    while (m->vals[slot] >= 0) {
        if (m->keys[slot] == k) return 0;
        slot = (slot + 1) & mask;
    }
    if (m->entry_count == m->entry_cap) {
        size_t ncap = m->entry_cap ? m->entry_cap * 2 : 1024;
        Entry_Pos *ne = realloc(m->entries, ncap * sizeof(Entry_Pos));
        if (!ne) return -1;
        m->entries = ne;
        m->entry_cap = ncap;
    }
    int idx = (int)m->entry_count;
    m->entries[m->entry_count].text = text;
    m->entries[m->entry_count].heading = heading;
    m->entry_count++;
    m->keys[slot] = k;
    m->vals[slot] = idx;
    m->used++;
    return 1;
}

static void collect_search(Handle *h, EB_Error_Code (*search)(EB_Book *),
                           Pos_Map *map, int *failed) {
    if (*failed) return;
    if (search(&h->book) != EB_SUCCESS) return;
    EB_Hit hits[512];
    for (;;) {
        int n = 0;
        if (eb_hit_list(&h->book, 512, hits, &n) != EB_SUCCESS) {
            *failed = 1;
            return;
        }
        if (n <= 0) break;
        for (int i = 0; i < n; i++) {
            if (pos_map_add(map, hits[i].text, hits[i].heading) < 0) {
                *failed = 1;
                return;
            }
        }
    }
}

int book_foreach_entry(void *vh, eb_entry_cb cb, void *ctx) {
    Handle *h = vh;
    if (!h || !cb) return -1;
    if (!h->selected) return -1;
    if (!eb_have_all_search(&h->book)) return 0;

    Pos_Map map;
    if (pos_map_init(&map, 1024) != 0) return -1;

    int failed = 0;
    collect_search(h, eb_search_all_kana, &map, &failed);
    collect_search(h, eb_search_all_asis, &map, &failed);
    collect_search(h, eb_search_all_alphabet, &map, &failed);
    if (failed) {
        pos_map_free(&map);
        return -1;
    }

    const size_t h_in_sz = 64 * 1024;
    const size_t t_in_sz = 1024 * 1024;
    const int h_out_sz = (int)(h_in_sz * 3 + 16);
    const int t_out_sz = (int)(t_in_sz * 3 + 16);
    char *hraw = malloc(h_in_sz);
    char *traw = malloc(t_in_sz);
    char *hout = malloc((size_t)h_out_sz);
    char *tout = malloc((size_t)t_out_sz);
    iconv_t cd = iconv_open("UTF-8", "EUC-JP");
    if (!hraw || !traw || !hout || !tout || cd == (iconv_t)-1) {
        free(hraw); free(traw); free(hout); free(tout);
        if (cd != (iconv_t)-1) iconv_close(cd);
        pos_map_free(&map);
        return -1;
    }

    int count = 0;
    size_t total = map.entry_count;
    for (size_t i = 0; i < total; i++) {
        EB_Position hp = map.entries[i].heading;
        EB_Position tp = map.entries[i].text;
        ssize_t hlen = 0;
        ssize_t tlen = 0;

        if (eb_seek_text(&h->book, &hp) != EB_SUCCESS) {
            failed = 1;
            break;
        }
        if (eb_read_heading(&h->book, NULL, &h->hookset, NULL,
                            h_in_sz, hraw, &hlen) != EB_SUCCESS) {
            failed = 1;
            break;
        }
        if (hlen < 0) {
            failed = 1;
            break;
        }

        if (eb_seek_text(&h->book, &tp) != EB_SUCCESS) {
            failed = 1;
            break;
        }
        if (eb_read_text(&h->book, NULL, &h->hookset, NULL,
                         t_in_sz, traw, &tlen) != EB_SUCCESS) {
            failed = 1;
            break;
        }
        if (tlen < 0) {
            failed = 1;
            break;
        }

        convert_using(cd, hraw, (size_t)hlen, hout, h_out_sz);
        convert_using(cd, traw, (size_t)tlen, tout, t_out_sz);
        count++;
        if (cb(ctx, hout, tout) != 0) break;
    }

    iconv_close(cd);
    free(hraw);
    free(traw);
    free(hout);
    free(tout);
    pos_map_free(&map);
    if (failed) return -1;
    return count;
}

int gaiji_png(void *vh, int wide, int code, char *out, int outsz) {
    Handle *h = vh;
    if (!h || !out || outsz <= 0) return -1;
    if (code < 0) return -1;

    EB_Book *book = &h->book;
    EB_Font_Code font = EB_FONT_16;
    if (eb_set_font(book, font) != EB_SUCCESS) {
        EB_Font_Code list[EB_MAX_FONTS];
        int count = 0;
        int i;
        if (eb_font_list(book, list, &count) != EB_SUCCESS || count <= 0)
            return -2;
        font = EB_FONT_INVALID;
        for (i = 0; i < count; i++) {
            if (eb_set_font(book, list[i]) == EB_SUCCESS) {
                font = list[i];
                break;
            }
        }
        if (font == EB_FONT_INVALID) return -2;
    }

    int width = 0;
    EB_Error_Code err;
    if (wide)
        err = eb_wide_font_width(book, &width);
    else
        err = eb_narrow_font_width(book, &width);
    if (err != EB_SUCCESS || width <= 0) return -3;

    int height = 0;
    if (eb_font_height2(font, &height) != EB_SUCCESS || height <= 0)
        return -4;

    char bitmap[EB_SIZE_WIDE_FONT_48];
    if (wide)
        err = eb_wide_font_character_bitmap(book, code, bitmap);
    else
        err = eb_narrow_font_character_bitmap(book, code, bitmap);
    if (err != EB_SUCCESS) return -5;

    char png[2048];
    size_t png_len = 0;
    if (eb_bitmap_to_png(bitmap, width, height, png, &png_len) != EB_SUCCESS)
        return -6;
    if (png_len == 0 || png_len > (size_t)outsz) return -7;

    memcpy(out, png, png_len);
    return (int)png_len;
}

int gaiji_font_list(void *vh, int *out, int max) {
    Handle *h = vh;
    EB_Font_Code list[EB_MAX_FONTS];
    int count = 0;
    if (!h || !out || max <= 0) return -1;
    if (eb_font_list(&h->book, list, &count) != EB_SUCCESS) return -2;
    int n = count < max ? count : max;
    for (int i = 0; i < n; i++) out[i] = list[i];
    return n;
}

/// Like gaiji_png but with an explicit EB font (0=16,1=24,2=30,3=48).
int gaiji_png_font(void *vh, int font_code, int wide, int code, char *out, int outsz) {
    Handle *h = vh;
    if (!h || !out || outsz <= 0 || code < 0) return -1;
    EB_Book *book = &h->book;
    if (eb_set_font(book, (EB_Font_Code)font_code) != EB_SUCCESS) return -8;
    int width = 0;
    EB_Error_Code err = wide ? eb_wide_font_width(book, &width) : eb_narrow_font_width(book, &width);
    if (err != EB_SUCCESS || width <= 0) return -3;
    int height = 0;
    if (eb_font_height2((EB_Font_Code)font_code, &height) != EB_SUCCESS || height <= 0) return -4;
    char bitmap[EB_SIZE_WIDE_FONT_48];
    err = wide ? eb_wide_font_character_bitmap(book, code, bitmap)
               : eb_narrow_font_character_bitmap(book, code, bitmap);
    if (err != EB_SUCCESS) return -5;
    char png[4096];
    size_t png_len = 0;
    if (eb_bitmap_to_png(bitmap, width, height, png, &png_len) != EB_SUCCESS) return -6;
    if (png_len == 0 || png_len > (size_t)outsz) return -7;
    memcpy(out, png, png_len);
    return (int)png_len;
}

void book_close(void *vh) {
    Handle *h = vh;
    if (!h) return;
    eb_finalize_hookset(&h->hookset);
    eb_finalize_book(&h->book);
    free(h);
}
