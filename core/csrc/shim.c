#include <eb/eb.h>
#include <eb/text.h>
#include <eb/error.h>
#include <iconv.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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
    (void)appendix; (void)container; (void)code; (void)argc; (void)argv;
    return eb_write_text_string(book, "*");  /* EUC-JP safe placeholder */
}

static const EB_Hook gaiji_hooks[] = {
    {EB_HOOK_NARROW_FONT, hook_gaiji},
    {EB_HOOK_WIDE_FONT, hook_gaiji},
    {EB_HOOK_NULL, NULL}
};


int dict_init(void) {
    if (!library_ready) {
        if (eb_initialize_library() != EB_SUCCESS) return -1;
        library_ready = 1;
    }
    return 0;
}

static void convert(const char *from, const char *to,
                    const char *in, size_t inlen, char *out, int outsz) {
    if (outsz <= 0) return;
    out[0] = 0;
    iconv_t cd = iconv_open(to, from);
    if (cd == (iconv_t)-1) return;
    char *ip = (char *)in;
    size_t ileft = inlen;
    char *op = out;
    size_t oleft = (size_t)outsz - 1;
    iconv(cd, &ip, &ileft, &op, &oleft);
    *op = 0;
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
    switch (method) {
        case 0: e = eb_search_word(&h->book, word); break;
        case 1: e = eb_search_endword(&h->book, word); break;
        case 2: e = eb_search_exactword(&h->book, word); break;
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

void book_close(void *vh) {
    Handle *h = vh;
    if (!h) return;
    eb_finalize_hookset(&h->hookset);
    eb_finalize_book(&h->book);
    free(h);
}
