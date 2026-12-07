#include "CBridgeHTTP.h"
#include <curl/curl.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>

struct response_buffer {
    unsigned char *bytes;
    size_t capacity, used;
    int exceeded;
};

static size_t receive(void *bytes, size_t size, size_t count, void *context) {
    struct response_buffer *buffer = context;
    if (size && count > (buffer->capacity - buffer->used) / size) {
        buffer->exceeded = 1;
        return 0;
    }
    size_t length = size * count;
    memcpy(buffer->bytes + buffer->used, bytes, length);
    buffer->used += length;
    return length;
}

static pthread_once_t initialise_once = PTHREAD_ONCE_INIT;
static CURLcode initialised;
static void initialise(void) { initialised = curl_global_init(CURL_GLOBAL_DEFAULT); }

int supvan_bridge_request(const char *url, const char *method, const char *authorization,
                          const void *body, size_t body_size, unsigned char *result,
                          size_t capacity, long timeout_ms, size_t *length, long *status) {
    pthread_once(&initialise_once, initialise);
    CURL *client = initialised == CURLE_OK ? curl_easy_init() : NULL;
    if (!client) return 2;
    struct response_buffer buffer = { result, capacity, 0, 0 };
    struct curl_slist *headers = curl_slist_append(NULL, authorization);
    int outcome = 2;
    if (!headers) goto done;
    struct curl_slist *json = curl_slist_append(headers, "Content-Type: application/json");
    if (!json) goto done;
    headers = json;
    // Only the Swift-validated loopback address is permitted. Do not consult ambient proxy settings.
    if (curl_easy_setopt(client, CURLOPT_NOPROXY, "*") != CURLE_OK ||
        curl_easy_setopt(client, CURLOPT_FOLLOWLOCATION, 0L) != CURLE_OK ||
        curl_easy_setopt(client, CURLOPT_NOSIGNAL, 1L) != CURLE_OK ||
        curl_easy_setopt(client, CURLOPT_TIMEOUT_MS, timeout_ms) != CURLE_OK ||
        curl_easy_setopt(client, CURLOPT_URL, url) != CURLE_OK ||
        curl_easy_setopt(client, CURLOPT_HTTPHEADER, headers) != CURLE_OK ||
        curl_easy_setopt(client, CURLOPT_WRITEFUNCTION, receive) != CURLE_OK ||
        curl_easy_setopt(client, CURLOPT_WRITEDATA, &buffer) != CURLE_OK) goto done;
    if (!strcmp(method, "POST")) {
        if (curl_easy_setopt(client, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)body_size) != CURLE_OK ||
            curl_easy_setopt(client, CURLOPT_POSTFIELDS, body ? body : "") != CURLE_OK) goto done;
    } else if (strcmp(method, "GET")) goto done;
    if (curl_easy_perform(client) == CURLE_OK &&
        curl_easy_getinfo(client, CURLINFO_RESPONSE_CODE, status) == CURLE_OK) {
        *length = buffer.used;
        outcome = 0;
    } else if (buffer.exceeded) outcome = 1;
done:
    curl_slist_free_all(headers);
    curl_easy_cleanup(client);
    return outcome;
}
