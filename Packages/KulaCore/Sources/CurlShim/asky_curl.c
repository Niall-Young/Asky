#include "asky_curl.h"

#include <pthread.h>
#include <stdlib.h>

struct asky_curl_handle {
    CURL *easy;
    struct curl_slist *headers;
    struct curl_slist *connect_to;
};

static void asky_curl_init_once(void) { curl_global_init(CURL_GLOBAL_DEFAULT); }

void asky_curl_global_init(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, asky_curl_init_once);
}

asky_curl_handle *asky_curl_new(void) {
    asky_curl_handle *handle = calloc(1, sizeof(asky_curl_handle));
    if (!handle) { return NULL; }
    handle->easy = curl_easy_init();
    if (!handle->easy) {
        free(handle);
        return NULL;
    }
    return handle;
}

void asky_curl_free(asky_curl_handle *handle) {
    if (!handle) { return; }
    if (handle->easy) { curl_easy_cleanup(handle->easy); }
    if (handle->headers) { curl_slist_free_all(handle->headers); }
    if (handle->connect_to) { curl_slist_free_all(handle->connect_to); }
    free(handle);
}

int asky_curl_set_url(asky_curl_handle *handle, const char *url) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_URL, url);
}

int asky_curl_set_connect_to(asky_curl_handle *handle, const char *entry) {
    struct curl_slist *list = curl_slist_append(handle->connect_to, entry);
    if (!list) { return (int)CURLE_OUT_OF_MEMORY; }
    handle->connect_to = list;
    return (int)curl_easy_setopt(handle->easy, CURLOPT_CONNECT_TO, handle->connect_to);
}

int asky_curl_set_proxy(asky_curl_handle *handle, const char *proxy) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_PROXY, proxy);
}

int asky_curl_set_proxy_type(asky_curl_handle *handle, int kind) {
    long value = kind == ASKY_PROXY_SOCKS5 ? CURLPROXY_SOCKS5 : CURLPROXY_HTTP;
    return (int)curl_easy_setopt(handle->easy, CURLOPT_PROXYTYPE, value);
}

int asky_curl_set_no_proxy(asky_curl_handle *handle, const char *hosts) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_NOPROXY, hosts);
}

int asky_curl_set_follow_location(asky_curl_handle *handle, int follow) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_FOLLOWLOCATION, (long)follow);
}

int asky_curl_set_ssl_verify(asky_curl_handle *handle, int verifyPeer, int verifyHost) {
    CURLcode code = curl_easy_setopt(handle->easy, CURLOPT_SSL_VERIFYPEER, (long)verifyPeer);
    if (code != CURLE_OK) { return (int)code; }
    return (int)curl_easy_setopt(handle->easy, CURLOPT_SSL_VERIFYHOST, (long)verifyHost);
}

int asky_curl_set_ca_info(asky_curl_handle *handle, const char *path) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_CAINFO, path);
}

int asky_curl_set_timeouts(asky_curl_handle *handle, long totalMilliseconds, long connectMilliseconds) {
    CURLcode code = curl_easy_setopt(handle->easy, CURLOPT_TIMEOUT_MS, totalMilliseconds);
    if (code != CURLE_OK) { return (int)code; }
    return (int)curl_easy_setopt(handle->easy, CURLOPT_CONNECTTIMEOUT_MS, connectMilliseconds);
}

int asky_curl_set_no_signal(asky_curl_handle *handle, int enabled) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_NOSIGNAL, (long)enabled);
}

int asky_curl_set_path_as_is(asky_curl_handle *handle, int enabled) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_PATH_AS_IS, (long)enabled);
}

int asky_curl_set_protocols(asky_curl_handle *handle, const char *protocols) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_PROTOCOLS_STR, protocols);
}

int asky_curl_set_accept_encoding(asky_curl_handle *handle, const char *encoding) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_ACCEPT_ENCODING, encoding);
}

int asky_curl_set_user_agent(asky_curl_handle *handle, const char *agent) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_USERAGENT, agent);
}

int asky_curl_set_custom_request(asky_curl_handle *handle, const char *method) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_CUSTOMREQUEST, method);
}

int asky_curl_set_post_fields(asky_curl_handle *handle, const void *bytes, size_t length) {
    /* The size must be known before the copy: without it curl measures the buffer with strlen(). */
    CURLcode code = curl_easy_setopt(handle->easy, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)length);
    if (code != CURLE_OK) { return (int)code; }
    return (int)curl_easy_setopt(handle->easy, CURLOPT_COPYPOSTFIELDS, bytes);
}

int asky_curl_add_header(asky_curl_handle *handle, const char *line) {
    struct curl_slist *list = curl_slist_append(handle->headers, line);
    if (!list) { return (int)CURLE_OUT_OF_MEMORY; }
    handle->headers = list;
    return (int)curl_easy_setopt(handle->easy, CURLOPT_HTTPHEADER, handle->headers);
}

int asky_curl_set_suppress_connect_headers(asky_curl_handle *handle, int enabled) {
    return (int)curl_easy_setopt(handle->easy, CURLOPT_SUPPRESS_CONNECT_HEADERS, (long)enabled);
}

int asky_curl_set_callbacks(asky_curl_handle *handle, asky_curl_write_cb write,
                            asky_curl_header_cb header, asky_curl_progress_cb progress, void *userdata) {
    CURLcode code = curl_easy_setopt(handle->easy, CURLOPT_WRITEFUNCTION, write);
    if (code != CURLE_OK) { return (int)code; }
    code = curl_easy_setopt(handle->easy, CURLOPT_WRITEDATA, userdata);
    if (code != CURLE_OK) { return (int)code; }
    code = curl_easy_setopt(handle->easy, CURLOPT_HEADERFUNCTION, header);
    if (code != CURLE_OK) { return (int)code; }
    code = curl_easy_setopt(handle->easy, CURLOPT_HEADERDATA, userdata);
    if (code != CURLE_OK) { return (int)code; }
    code = curl_easy_setopt(handle->easy, CURLOPT_NOPROGRESS, 0L);
    if (code != CURLE_OK) { return (int)code; }
    code = curl_easy_setopt(handle->easy, CURLOPT_XFERINFOFUNCTION, progress);
    if (code != CURLE_OK) { return (int)code; }
    return (int)curl_easy_setopt(handle->easy, CURLOPT_XFERINFODATA, userdata);
}

int asky_curl_perform(asky_curl_handle *handle) {
    switch (curl_easy_perform(handle->easy)) {
    case CURLE_OK: return ASKY_CURL_OK;
    case CURLE_OPERATION_TIMEDOUT: return ASKY_CURL_TIMED_OUT;
    case CURLE_COULDNT_CONNECT: return ASKY_CURL_CANNOT_CONNECT;
    case CURLE_COULDNT_RESOLVE_HOST:
    case CURLE_COULDNT_RESOLVE_PROXY: return ASKY_CURL_CANNOT_RESOLVE;
    case CURLE_PEER_FAILED_VERIFICATION:
    case CURLE_SSL_CACERT_BADFILE:
    case CURLE_SSL_CERTPROBLEM:
    case CURLE_SSL_CONNECT_ERROR:
    case CURLE_SSL_CIPHER: return ASKY_CURL_TLS_FAILED;
    case CURLE_ABORTED_BY_CALLBACK: return ASKY_CURL_ABORTED;
    case CURLE_WRITE_ERROR: return ASKY_CURL_WRITE_ERROR;
    default: return ASKY_CURL_OTHER;
    }
}
