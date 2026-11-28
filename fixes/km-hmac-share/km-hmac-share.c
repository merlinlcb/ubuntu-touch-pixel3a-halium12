/*
 * km-hmac-share: perform Keymaster 4.x HMAC key agreement on Halium.
 *
 * On Android 12 the keystore2 daemon makes every Keymaster (TEE and StrongBox) agree on a
 * shared HMAC key at boot (getHmacSharingParameters + computeSharedHmac). Halium's system image
 * has no keystore2, so the agreement never happens; TEE apps that need the auth-token key then
 * fail (e.g. the Pixel 3a FPC fingerprint TA: KEYMASTER_GET_AUTH_TOKEN_KEY -> -24, so
 * fpc_hal_open fails and there is no fingerprint sensor). This tool does only that agreement.
 *
 * usage: km-hmac-share FQINSTANCE...   e.g.
 *   km-hmac-share android.hardware.keymaster@4.0::IKeymasterDevice/default \
 *                 android.hardware.keymaster@4.1::IKeymasterDevice/strongbox
 */
#include <gbinder.h>
#include <glib.h>
#include <stdio.h>
#include <string.h>

#define KM40_IFACE "android.hardware.keymaster@4.0::IKeymasterDevice"
#define TX_GET_HMAC_SHARING_PARAMETERS 2   /* IKeymasterDevice@4.0 method #2 */
#define TX_COMPUTE_SHARED_HMAC 3          /* IKeymasterDevice@4.0 method #3 */
#define NONCE_SIZE 32

/* struct HmacSharingParameters { vec<uint8_t> seed; uint8_t[32] nonce; } */
typedef struct {
    GBinderHidlVec seed;
    guint8 nonce[NONCE_SIZE];
} HmacSharingParameters;
G_STATIC_ASSERT(sizeof(HmacSharingParameters) == 48);

typedef struct { GBinderHidlVec vec; } ParamsVec;   /* top-level vec<HmacSharingParameters> */

static const GBinderWriterField hsp_f[] = {
    GBINDER_WRITER_FIELD_HIDL_VEC_BYTE(HmacSharingParameters, seed),
    GBINDER_WRITER_FIELD_END()
};
static const GBinderWriterType hsp_t = { GBINDER_WRITER_STRUCT_NAME_AND_SIZE(HmacSharingParameters), hsp_f };
static const GBinderWriterField pv_f[] = {
    GBINDER_WRITER_FIELD_HIDL_VEC(ParamsVec, vec, &hsp_t),
    GBINDER_WRITER_FIELD_END()
};
static const GBinderWriterType pv_t = { GBINDER_WRITER_STRUCT_NAME_AND_SIZE(ParamsVec), pv_f };

typedef struct {
    const char* name;
    GBinderClient* client;
    GByteArray* seed;
    guint8 nonce[NONCE_SIZE];
} Km;

/* Same ordering as Android's keymaster utils: seed (lexicographic), then nonce */
static gint cmp_params(gconstpointer a, gconstpointer b)
{
    const Km* x = *(const Km* const*) a;
    const Km* y = *(const Km* const*) b;
    guint n = MIN(x->seed->len, y->seed->len);
    int c = n ? memcmp(x->seed->data, y->seed->data, n) : 0;
    if (c) return c;
    if (x->seed->len != y->seed->len) return x->seed->len < y->seed->len ? -1 : 1;
    return memcmp(x->nonce, y->nonce, NONCE_SIZE);
}

static GBinderRemoteObject* wait_service(GBinderServiceManager* sm, const char* fq, int seconds)
{
    for (int i = 0; i < seconds; i++) {
        int status = 0;
        GBinderRemoteObject* o = gbinder_servicemanager_get_service_sync(sm, fq, &status);
        if (o) return gbinder_remote_object_ref(o);
        g_usleep(G_USEC_PER_SEC);
    }
    return NULL;
}

static gboolean get_params(Km* km)
{
    int status = 0;
    GBinderRemoteReply* reply = gbinder_client_transact_sync_reply(km->client,
        TX_GET_HMAC_SHARING_PARAMETERS, NULL, &status);
    if (!reply || status != GBINDER_STATUS_OK) {
        fprintf(stderr, "%s: getHmacSharingParameters transaction failed (%d)\n", km->name, status);
        return FALSE;
    }
    GBinderReader r;
    gint32 hidl_status = -1, err = -1;
    gbinder_remote_reply_init_reader(reply, &r);
    gbinder_reader_read_int32(&r, &hidl_status);
    gbinder_reader_read_int32(&r, &err);
    const HmacSharingParameters* p = gbinder_reader_read_hidl_struct(&r, HmacSharingParameters);
    gboolean ok = hidl_status == 0 && err == 0 && p;
    if (ok) {
        km->seed = g_byte_array_new();
        if (p->seed.count && p->seed.data.ptr)
            g_byte_array_append(km->seed, p->seed.data.ptr, p->seed.count);
        memcpy(km->nonce, p->nonce, NONCE_SIZE);
        printf("%s: sharing parameters ok (seed %u bytes)\n", km->name, km->seed->len);
    } else {
        fprintf(stderr, "%s: getHmacSharingParameters status %d error %d\n", km->name, hidl_status, err);
    }
    gbinder_remote_reply_unref(reply);
    return ok;
}

static GByteArray* compute(Km* km, GPtrArray* sorted)
{
    GBinderLocalRequest* req = gbinder_client_new_request(km->client);
    GBinderWriter w;
    gbinder_local_request_init_writer(req, &w);

    ParamsVec* pv = gbinder_writer_new0(&w, ParamsVec);
    HmacSharingParameters* arr = gbinder_writer_malloc0(&w, sizeof(HmacSharingParameters) * sorted->len);
    for (guint i = 0; i < sorted->len; i++) {
        const Km* k = g_ptr_array_index(sorted, i);
        arr[i].seed.data.ptr = k->seed->len ? gbinder_writer_memdup(&w, k->seed->data, k->seed->len) : NULL;
        arr[i].seed.count = k->seed->len;
        arr[i].seed.owns_buffer = TRUE;
        memcpy(arr[i].nonce, k->nonce, NONCE_SIZE);
    }
    pv->vec.data.ptr = arr;
    pv->vec.count = sorted->len;
    pv->vec.owns_buffer = TRUE;
    gbinder_writer_append_struct(&w, pv, &pv_t, NULL);

    int status = 0;
    GBinderRemoteReply* reply = gbinder_client_transact_sync_reply(km->client,
        TX_COMPUTE_SHARED_HMAC, req, &status);
    gbinder_local_request_unref(req);
    if (!reply || status != GBINDER_STATUS_OK) {
        fprintf(stderr, "%s: computeSharedHmac transaction failed (%d)\n", km->name, status);
        return NULL;
    }
    GBinderReader r;
    gint32 hidl_status = -1, err = -1;
    gsize count = 0;
    gbinder_remote_reply_init_reader(reply, &r);
    gbinder_reader_read_int32(&r, &hidl_status);
    gbinder_reader_read_int32(&r, &err);
    const guint8* check = gbinder_reader_read_hidl_byte_vec(&r, &count);
    GByteArray* out = NULL;
    if (hidl_status == 0 && err == 0 && check && count) {
        out = g_byte_array_new();
        g_byte_array_append(out, check, count);
        printf("%s: computeSharedHmac ok (check %zu bytes)\n", km->name, count);
    } else {
        fprintf(stderr, "%s: computeSharedHmac status %d error %d\n", km->name, hidl_status, err);
    }
    gbinder_remote_reply_unref(reply);
    return out;
}

int main(int argc, char* argv[])
{
    if (argc < 2) {
        fprintf(stderr, "usage: %s FQINSTANCE...\n", argv[0]);
        return 2;
    }
    GBinderServiceManager* sm = gbinder_servicemanager_new("/dev/hwbinder");
    if (!sm) { fprintf(stderr, "no hwservicemanager\n"); return 1; }

    GPtrArray* kms = g_ptr_array_new();
    for (int i = 1; i < argc; i++) {
        GBinderRemoteObject* o = wait_service(sm, argv[i], 60);
        if (!o) { fprintf(stderr, "%s: not available, skipping\n", argv[i]); continue; }
        Km* km = g_new0(Km, 1);
        km->name = argv[i];
        km->client = gbinder_client_new(o, KM40_IFACE);
        gbinder_remote_object_unref(o);
        if (get_params(km)) g_ptr_array_add(kms, km);
    }
    if (kms->len == 0) { fprintf(stderr, "no keymaster answered\n"); return 1; }

    GPtrArray* sorted = g_ptr_array_new();
    for (guint i = 0; i < kms->len; i++) g_ptr_array_add(sorted, g_ptr_array_index(kms, i));
    g_ptr_array_sort(sorted, cmp_params);

    GByteArray* first = NULL;
    int rc = 0;
    for (guint i = 0; i < kms->len; i++) {
        GByteArray* check = compute(g_ptr_array_index(kms, i), sorted);
        if (!check) { rc = 1; continue; }
        if (!first) first = check;
        else if (check->len != first->len || memcmp(check->data, first->data, check->len)) {
            fprintf(stderr, "sharing check MISMATCH between keymasters\n");
            rc = 1;
        }
    }
    if (rc == 0) printf("HMAC key agreed by %u keymaster(s)\n", kms->len);
    return rc;
}
