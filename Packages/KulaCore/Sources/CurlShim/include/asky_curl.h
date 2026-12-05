#ifndef ASKY_CURL_H
#define ASKY_CURL_H

#include <curl/curl.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Result codes the Swift side reasons about; curl's own enum stays inside the shim. */
#define ASKY_CURL_OK 0
#define ASKY_CURL_TIMED_OUT 1
#define ASKY_CURL_CANNOT_CONNECT 2
#define ASKY_CURL_CANNOT_RESOLVE 3
#define ASKY_CURL_TLS_FAILED 4
#define ASKY_CURL_ABORTED 5
#define ASKY_CURL_WRITE_ERROR 6
#define ASKY_CURL_OTHER 7

#define ASKY_PROXY_HTTP 0
#define ASKY_PROXY_SOCKS5 1

typedef size_t (*asky_curl_write_cb)(char *ptr, size_t size, size_t nmemb, void *userdata);
typedef size_t (*asky_curl_header_cb)(char *ptr, size_t size, size_t nmemb, void *userdata);
typedef int (*asky_curl_progress_cb)(void *userdata, curl_off_t dltotal, curl_off_t dlnow,
                                     curl_off_t ultotal, curl_off_t ulnow);

/* Owns the easy handle and every list it was handed, so nothing outlives the transfer. */
typedef struct asky_curl_handle asky_curl_handle;

void asky_curl_global_init(void);
asky_curl_handle *asky_curl_new(void);
void asky_curl_free(asky_curl_handle *handle);

int asky_curl_set_url(asky_curl_handle *handle, const char *url);
int asky_curl_set_connect_to(asky_curl_handle *handle, const char *entry);
int asky_curl_set_proxy(asky_curl_handle *handle, const char *proxy);
int asky_curl_set_proxy_type(asky_curl_handle *handle, int kind);
int asky_curl_set_no_proxy(asky_curl_handle *handle, const char *hosts);
int asky_curl_set_follow_location(asky_curl_handle *handle, int follow);
int asky_curl_set_ssl_verify(asky_curl_handle *handle, int verifyPeer, int verifyHost);
int asky_curl_set_ca_info(asky_curl_handle *handle, const char *path);
int asky_curl_set_timeouts(asky_curl_handle *handle, long totalMilliseconds, long connectMilliseconds);
int asky_curl_set_no_signal(asky_curl_handle *handle, int enabled);
int asky_curl_set_path_as_is(asky_curl_handle *handle, int enabled);
int asky_curl_set_protocols(asky_curl_handle *handle, const char *protocols);
int asky_curl_set_accept_encoding(asky_curl_handle *handle, const char *encoding);
int asky_curl_set_user_agent(asky_curl_handle *handle, const char *agent);
int asky_curl_set_custom_request(asky_curl_handle *handle, const char *method);
int asky_curl_set_post_fields(asky_curl_handle *handle, const void *bytes, size_t length);
int asky_curl_add_header(asky_curl_handle *handle, const char *line);
int asky_curl_set_suppress_connect_headers(asky_curl_handle *handle, int enabled);
int asky_curl_set_callbacks(asky_curl_handle *handle, asky_curl_write_cb write,
                            asky_curl_header_cb header, asky_curl_progress_cb progress, void *userdata);

int asky_curl_perform(asky_curl_handle *handle);

#ifdef __cplusplus
}
#endif

#endif
