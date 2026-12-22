/* Are named keys kept, the way Windows keeps them? Sign-ins that bind a token to
 * a key (DPoP, in the Epic Games Launcher) create one, sign with it, and expect
 * to find it again in another process and on another day.
 *
 *   probe_ncrypt.exe create   makes the keys, has a second process use one, and
 *                             tries the errors. Leaves two keys behind.
 *   probe_ncrypt.exe again    finds those two keys, uses them and deletes them.
 *                             Run it after the Wine server has stopped.
 *
 * Prints "FAIL ..." for every answer that is wrong and exits 1, or "ok".
 */
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <ncrypt.h>
#include <stdio.h>
#include <string.h>

/* any character can be in a key name */
#define NAME L"BMA probe\\dpop: key?"
#define SAME_NAME L"bma PROBE\\DPoP: KEY?"
#define RSA_NAME L"BMA probe RSA"
#define OTHER_NAME L"BMA probe other"

static int failed;
static NCRYPT_PROV_HANDLE provider;
static BYTE hash[32] = {1, 2, 3, 4, 5, 6, 7, 8};

static void is(int line, const char *what, SECURITY_STATUS got, SECURITY_STATUS wanted)
{
    if (got == wanted) return;
    printf("FAIL line %d: %s gave %#lx, not %#lx\n", line, what, (unsigned long)got, (unsigned long)wanted);
    failed = 1;
}
#define IS(call, wanted) is(__LINE__, #call, call, wanted)
#define OK(call) IS(call, ERROR_SUCCESS)
#define CHECK(x) is(__LINE__, #x, !(x), 0)

static SECURITY_STATUS create(NCRYPT_KEY_HANDLE *key, const WCHAR *algorithm, const WCHAR *name, DWORD flags)
{
    *key = 0;
    return NCryptCreatePersistedKey(provider, key, algorithm, name, 0, flags);
}

static SECURITY_STATUS open_key(NCRYPT_KEY_HANDLE *key, const WCHAR *name, DWORD flags)
{
    *key = 0;
    return NCryptOpenKey(provider, key, name, 0, flags);
}

static DWORD sign(NCRYPT_KEY_HANDLE key, BYTE *signature)
{
    BCRYPT_PKCS1_PADDING_INFO padding = {BCRYPT_SHA256_ALGORITHM};
    WCHAR group[32] = {0};
    DWORD size = 0, len = 0;

    OK(NCryptGetProperty(key, NCRYPT_ALGORITHM_GROUP_PROPERTY, (BYTE *)group, sizeof(group), &len, 0));
    if (!wcscmp(group, L"RSA")) OK(NCryptSignHash(key, &padding, hash, sizeof(hash), signature, 512, &size, BCRYPT_PAD_PKCS1));
    else OK(NCryptSignHash(key, NULL, hash, sizeof(hash), signature, 512, &size, 0));
    return size;
}

static void verify(NCRYPT_KEY_HANDLE key, BYTE *signature, DWORD size, int rsa)
{
    BCRYPT_PKCS1_PADDING_INFO padding = {BCRYPT_SHA256_ALGORITHM};

    OK(NCryptVerifySignature(key, rsa ? &padding : NULL, hash, sizeof(hash), signature, size,
                             rsa ? BCRYPT_PAD_PKCS1 : 0));
}

static DWORD public_part(NCRYPT_KEY_HANDLE key, BYTE *blob)
{
    DWORD size = 0;

    OK(NCryptExportKey(key, 0, BCRYPT_ECCPUBLIC_BLOB, NULL, blob, 512, &size, 0));
    return size;
}

/* The second process: opens the key, signs, and says what it found. */
static int other_process(const char *path)
{
    BYTE signature[512], blob[512];
    NCRYPT_KEY_HANDLE key;
    DWORD sizes[2], written;
    HANDLE file;

    OK(open_key(&key, SAME_NAME, 0));
    if (!key) return 1;
    sizes[0] = sign(key, signature);
    sizes[1] = public_part(key, blob);
    file = CreateFileA(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    WriteFile(file, sizes, sizeof(sizes), &written, NULL);
    WriteFile(file, signature, sizes[0], &written, NULL);
    WriteFile(file, blob, sizes[1], &written, NULL);
    CloseHandle(file);
    NCryptFreeObject(key);
    return failed;
}

static void use_from_a_second_process(NCRYPT_KEY_HANDLE key)
{
    BYTE theirs[512], blob[512], my_blob[512];
    STARTUPINFOA startup = {sizeof(startup)};
    PROCESS_INFORMATION process;
    char self[MAX_PATH], path[MAX_PATH], command[3 * MAX_PATH];
    DWORD sizes[2] = {0}, read, code = 1;
    HANDLE file;

    GetModuleFileNameA(NULL, self, sizeof(self));
    GetTempPathA(sizeof(path), path);
    strcat(path, "bma-ncrypt-answer");
    DeleteFileA(path);
    snprintf(command, sizeof(command), "\"%s\" other \"%s\"", self, path);
    fflush(stdout);
    if (!CreateProcessA(NULL, command, NULL, NULL, TRUE, 0, NULL, NULL, &startup, &process))
    {
        is(__LINE__, "CreateProcess", GetLastError(), 0);
        return;
    }
    WaitForSingleObject(process.hProcess, 60000);
    GetExitCodeProcess(process.hProcess, &code);
    CHECK(code == 0);

    file = CreateFileA(path, GENERIC_READ, 0, NULL, OPEN_EXISTING, 0, NULL);
    CHECK(file != INVALID_HANDLE_VALUE);
    if (file == INVALID_HANDLE_VALUE) return;
    ReadFile(file, sizes, sizeof(sizes), &read, NULL);
    CHECK(sizes[0] == 64 && sizes[1] == 72);
    ReadFile(file, theirs, min(sizes[0], sizeof(theirs)), &read, NULL);
    ReadFile(file, blob, min(sizes[1], sizeof(blob)), &read, NULL);
    CloseHandle(file);
    DeleteFileA(path);

    verify(key, theirs, sizes[0], 0);
    CHECK(public_part(key, my_blob) == sizes[1] && !memcmp(my_blob, blob, sizes[1]));
}

static void make_keys(void)
{
    BYTE signature[512], blob[512], new_blob[512];
    NCRYPT_KEY_HANDLE key, second, third;
    DWORD size, policy, len;
    WCHAR text[64];

    /* a run that failed may have left keys behind */
    if (!open_key(&key, NAME, 0)) NCryptDeleteKey(key, 0);
    if (!open_key(&key, RSA_NAME, 0)) NCryptDeleteKey(key, 0);

    IS(open_key(&key, NAME, 0), NTE_BAD_KEYSET);

    OK(create(&key, BCRYPT_ECDSA_P256_ALGORITHM, NAME, 0));
    IS(open_key(&second, NAME, 0), NTE_BAD_KEYSET); /* not before it is finalized */
    OK(NCryptFinalizeKey(key, 0));

    IS(create(&second, BCRYPT_ECDSA_P256_ALGORITHM, NAME, 0), NTE_EXISTS);
    IS(create(&second, BCRYPT_ECDSA_P256_ALGORITHM, SAME_NAME, 0), NTE_EXISTS);
    IS(open_key(&second, NAME, NCRYPT_MACHINE_KEY_FLAG), NTE_BAD_KEYSET);
    IS(open_key(&second, NAME, 0x1000), NTE_BAD_FLAGS);

    size = sign(key, signature);
    CHECK(size == 64);
    verify(key, signature, size, 0);
    CHECK(public_part(key, blob) == 72);
    IS(NCryptExportKey(key, 0, BCRYPT_ECCPRIVATE_BLOB, NULL, new_blob, sizeof(new_blob), &len, 0), NTE_NOT_SUPPORTED);
    policy = NCRYPT_ALLOW_EXPORT_FLAG | NCRYPT_ALLOW_PLAINTEXT_EXPORT_FLAG;
    IS(NCryptSetProperty(key, NCRYPT_EXPORT_POLICY_PROPERTY, (BYTE *)&policy, sizeof(policy), 0), NTE_NOT_SUPPORTED);

    use_from_a_second_process(key);

    /* what an unfinalized key deletes is itself, not the stored key of that name */
    OK(create(&second, BCRYPT_ECDSA_P256_ALGORITHM, NAME, NCRYPT_OVERWRITE_KEY_FLAG));
    OK(NCryptDeleteKey(second, 0));
    OK(open_key(&second, NAME, 0));
    CHECK(public_part(second, new_blob) == 72 && !memcmp(blob, new_blob, 72));
    OK(NCryptGetProperty(second, NCRYPT_NAME_PROPERTY, (BYTE *)text, sizeof(text), &len, 0));
    CHECK(!wcscmp(text, NAME));
    OK(NCryptGetProperty(second, NCRYPT_ALGORITHM_PROPERTY, (BYTE *)text, sizeof(text), &len, 0));
    CHECK(!wcscmp(text, BCRYPT_ECDSA_P256_ALGORITHM));
    IS(NCryptExportKey(second, 0, BCRYPT_ECCPRIVATE_BLOB, NULL, new_blob, sizeof(new_blob), &len, 0), NTE_NOT_SUPPORTED);
    OK(NCryptFreeObject(second));

    /* overwriting, and then an exportable key */
    OK(create(&second, BCRYPT_ECDSA_P256_ALGORITHM, NAME, NCRYPT_OVERWRITE_KEY_FLAG));
    OK(NCryptSetProperty(second, NCRYPT_EXPORT_POLICY_PROPERTY, (BYTE *)&policy, sizeof(policy), 0));
    OK(NCryptFinalizeKey(second, 0));
    CHECK(public_part(second, new_blob) == 72 && memcmp(blob, new_blob, 72));
    OK(open_key(&third, NAME, 0));
    CHECK(public_part(third, blob) == 72 && !memcmp(blob, new_blob, 72));
    OK(NCryptExportKey(third, 0, BCRYPT_ECCPRIVATE_BLOB, NULL, new_blob, sizeof(new_blob), &len, 0));
    CHECK(len == 104);
    OK(NCryptFreeObject(third));
    OK(NCryptFreeObject(second));
    OK(NCryptFreeObject(key));

    /* two that are made at once: the first to be finalized wins */
    if (!open_key(&key, OTHER_NAME, 0)) NCryptDeleteKey(key, 0);
    OK(create(&key, BCRYPT_ECDSA_P384_ALGORITHM, OTHER_NAME, 0));
    OK(create(&second, BCRYPT_ECDSA_P384_ALGORITHM, OTHER_NAME, 0));
    OK(NCryptFinalizeKey(key, 0));
    IS(NCryptFinalizeKey(second, 0), NTE_EXISTS);
    OK(NCryptFreeObject(second));
    OK(NCryptDeleteKey(key, 0));
    IS(open_key(&key, OTHER_NAME, 0), NTE_BAD_KEYSET);

    /* machine keys are apart */
    OK(create(&key, BCRYPT_ECDSA_P521_ALGORITHM, OTHER_NAME, NCRYPT_MACHINE_KEY_FLAG | NCRYPT_OVERWRITE_KEY_FLAG));
    OK(NCryptFinalizeKey(key, 0));
    IS(open_key(&second, OTHER_NAME, 0), NTE_BAD_KEYSET);
    OK(open_key(&second, OTHER_NAME, NCRYPT_MACHINE_KEY_FLAG));
    size = sign(second, signature);
    verify(key, signature, size, 0);
    OK(NCryptFreeObject(second));
    OK(NCryptDeleteKey(key, 0));

    OK(create(&key, BCRYPT_RSA_ALGORITHM, RSA_NAME, 0));
    size = 2048;
    OK(NCryptSetProperty(key, NCRYPT_LENGTH_PROPERTY, (BYTE *)&size, sizeof(size), 0));
    OK(NCryptFinalizeKey(key, 0));
    OK(NCryptFreeObject(key));

    /* keys without a name are as they were */
    OK(create(&key, BCRYPT_ECDSA_P256_ALGORITHM, NULL, 0));
    OK(NCryptFinalizeKey(key, 0));
    OK(NCryptDeleteKey(key, 0));
}

static void find_keys_again(void)
{
    BYTE signature[512];
    NCRYPT_KEY_HANDLE key, second;
    DWORD size;

    OK(open_key(&key, NAME, 0));
    if (key)
    {
        size = sign(key, signature);
        verify(key, signature, size, 0);
        OK(open_key(&second, NAME, 0));
        OK(NCryptDeleteKey(key, 0));
        IS(open_key(&key, NAME, 0), NTE_BAD_KEYSET);
        IS(NCryptDeleteKey(second, 0), NTE_BAD_KEYSET);
        NCryptFreeObject(second);
    }

    OK(open_key(&key, RSA_NAME, 0));
    if (key)
    {
        size = sign(key, signature);
        CHECK(size == 256);
        verify(key, signature, size, 1);
        OK(NCryptDeleteKey(key, 0));
    }
}

int main(int argc, char **argv)
{
    OK(NCryptOpenStorageProvider(&provider, MS_KEY_STORAGE_PROVIDER, 0));
    if (argc > 2 && !strcmp(argv[1], "other")) return other_process(argv[2]);
    if (argc > 1 && !strcmp(argv[1], "create")) make_keys();
    else if (argc > 1 && !strcmp(argv[1], "again")) find_keys_again();
    else { puts("probe_ncrypt.exe create|again"); return 64; }
    NCryptFreeObject(provider);
    if (!failed) puts("ok");
    return failed;
}
