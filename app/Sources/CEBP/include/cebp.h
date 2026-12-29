#ifndef CEBP_H
#define CEBP_H

#ifdef __cplusplus
extern "C" {
#endif

int dict_init(void);
void *book_open(const char *path);
int book_subbook_count(void *h);
int book_subbook_title(void *h, int idx, char *out, int outsz);
int book_select(void *h, int idx);
int book_search(void *h, int method, const char *word, int max);
int book_hit_heading(void *h, int i, char *out, int outsz);
int book_hit_text(void *h, int i, char *out, int outsz);
void book_close(void *h);
int scan_books_c(const char *root, char *out, int outsz);
int gaiji_png(void *vh, int wide, int code, char *out, int outsz);
int ft_build_c(const char *book_path, const char *db_path, char *err, int errsz);
int ft_search_c(const char *db_path, const char *query, int limit, char *out, int outsz);
int ft_heading_search_c(const char *db_path, const char *query, int limit, char *out, int outsz);
int ft_backlinks_c(const char *db_path, const char *term, int limit, char *out, int outsz);
int ft_marker_segment_c(const char *db_path, const char *marker, char *out, int outsz);
int mdict_search_c(const char *mdx_path, const char *query, int method, int limit, char *out, int outsz);
int mdict_scan_c(const char *root, char *out, int outsz);
int mdict_resource_c(const char *mdx_path, const char *res_name, char *out, int outsz);

#ifdef __cplusplus
}
#endif

#endif
