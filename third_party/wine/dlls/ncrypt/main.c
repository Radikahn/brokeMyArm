/*
 * New cryptographic library (ncrypt.dll)
 *
 * Copyright 2016 Alex Henrie
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with this library; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA
 */

#include <stdarg.h>
#include <stdlib.h>

#include "ntstatus.h"
#include "windef.h"
#include "winbase.h"
#include "winnls.h"
#include "wincrypt.h"
#include "sddl.h"
#include "shlobj.h"
#include "ncrypt.h"
#include "bcrypt.h"
#include "wine/debug.h"

WINE_DEFAULT_DEBUG_CHANNEL(ncrypt);

enum algid
{
    /* symmetric */
    AES,
    /* asymmetric */
    RSA,
    DSA,
    ECDSA,
    ECDSA_P256,
    ECDSA_P384,
    ECDSA_P521,
};

enum object_type
{
    KEY,
    PROVIDER,
};

struct object_property
{
    WCHAR *key;
    DWORD  value_size;
    void  *value;
};

struct object
{
    enum object_type        type;
    LONG                    refs;
    DWORD                   num_properties;
    struct object_property *properties;
};

struct key
{
    struct object     obj;
    enum algid        algid;
    BCRYPT_KEY_HANDLE handle;
    WCHAR            *name;        /* NULL for a key that only lives in this handle */
    BOOL              machine;
    BOOL              overwrite;
    BOOL              created;     /* by NCryptCreatePersistedKey or NCryptOpenKey: the export policy counts */
    BOOL              finalized;
};

struct provider
{
    struct object obj;
};

static SECURITY_STATUS map_ntstatus(NTSTATUS status)
{
    switch (status)
    {
    case STATUS_INVALID_HANDLE:    return NTE_INVALID_HANDLE;
    case STATUS_INVALID_SIGNATURE: return NTE_BAD_SIGNATURE;
    case STATUS_SUCCESS:           return ERROR_SUCCESS;
    case STATUS_INVALID_PARAMETER: return NTE_INVALID_PARAMETER;
    case STATUS_NO_MEMORY:         return NTE_NO_MEMORY;
    case STATUS_NOT_SUPPORTED:     return NTE_NOT_SUPPORTED;
    case NTE_BAD_DATA:             return NTE_BAD_DATA;
    case STATUS_BUFFER_TOO_SMALL:  return NTE_BUFFER_TOO_SMALL;
    default:
        FIXME("unhandled status %#lx\n", status);
        return NTE_INTERNAL_ERROR;
    }
}

static struct key *allocate_key(void)
{
    struct key *ret;
    if (!(ret = calloc(1, sizeof(*ret)))) return NULL;
    ret->obj.type = KEY;
    ret->obj.refs = 1;
    return ret;
}

static struct provider *allocate_provider(void)
{
    struct provider *ret;
    if (!(ret = calloc(1, sizeof(*ret)))) return NULL;
    ret->obj.type = PROVIDER;
    ret->obj.refs = 1;
    return ret;
}

static void provider_addref(NCRYPT_PROV_HANDLE handle)
{
    struct provider *provider = (struct provider *)handle;
    InterlockedIncrement(&provider->obj.refs);
}

static struct object_property *get_object_property(struct object *object, const WCHAR *name)
{
    unsigned int i;
    for (i = 0; i < object->num_properties; i++)
    {
        struct object_property *property = &object->properties[i];
        if (!lstrcmpW(property->key, name)) return property;
    }
    return NULL;
}

struct object_property *add_object_property(struct object *object, const WCHAR *name)
{
    struct object_property *property;

    if (!object->num_properties)
    {
        if (!(object->properties = malloc(sizeof(*property))))
        {
            ERR("Error allocating memory.\n");
            return NULL;
        }
        property = &object->properties[object->num_properties++];
    }
    else
    {
        struct object_property *tmp;
        if (!(tmp = realloc(object->properties, sizeof(*property) * (object->num_properties + 1))))
        {
            ERR("Error allocating memory.\n");
            return NULL;
        }
        object->properties = tmp;
        property = &object->properties[object->num_properties++];
    }

    memset(property, 0, sizeof(*property));
    if (!(property->key = wcsdup(name)))
    {
        ERR("Error allocating memory.\n");
        return NULL;
    }

    return property;
}

static SECURITY_STATUS set_object_property(struct object *object, const WCHAR *name, BYTE *value, DWORD value_size)
{
    struct object_property *property = get_object_property(object, name);
    void *tmp;

    if (!property && !(property = add_object_property(object, name))) return NTE_NO_MEMORY;

    property->value_size = value_size;
    if (!(tmp = realloc(property->value, value_size)))
    {
        ERR("Error allocating memory.\n");
        free(property->key);
        property->key = NULL;
        return NTE_NO_MEMORY;
    }

    property->value = tmp;
    memcpy(property->value, value, value_size);

    return ERROR_SUCCESS;
}

static void free_object(struct object *object)
{
    unsigned int i;

    for (i = 0; i < object->num_properties; i++)
    {
        if (object->properties[i].key && !wcscmp(object->properties[i].key, NCRYPT_PROVIDER_HANDLE_PROPERTY))
            NCryptFreeObject(*(NCRYPT_HANDLE *)object->properties[i].value);

        free(object->properties[i].key);
        free(object->properties[i].value);
    }
    if (object->type == KEY) free(((struct key *)object)->name);
    free(object->properties);
    free(object);
}

static struct key *create_key_object(enum algid algid, NCRYPT_PROV_HANDLE provider)
{
    NCRYPT_SUPPORTED_LENGTHS supported_lengths = {512, 16384, 8, 1024};
    struct key *key;
    DWORD dw_value;

    if (!(key = allocate_key())) return NULL;

    switch (algid)
    {
    case RSA:
        key->algid = RSA;
        set_object_property(&key->obj, NCRYPT_ALGORITHM_PROPERTY, (BYTE *)BCRYPT_RSA_ALGORITHM,
                            sizeof(BCRYPT_RSA_ALGORITHM));
        set_object_property(&key->obj, NCRYPT_ALGORITHM_GROUP_PROPERTY, (BYTE *)BCRYPT_RSA_ALGORITHM,
                            sizeof(BCRYPT_RSA_ALGORITHM));
        set_object_property(&key->obj, NCRYPT_LENGTHS_PROPERTY, (BYTE *)&supported_lengths,
                            sizeof(supported_lengths));
        dw_value = 128;
        set_object_property(&key->obj, NCRYPT_BLOCK_LENGTH_PROPERTY, (BYTE *)&dw_value, sizeof(dw_value));
        dw_value = 128;
        set_object_property(&key->obj, BCRYPT_SIGNATURE_LENGTH, (BYTE *)&dw_value, sizeof(dw_value));
        break;

    case ECDSA_P256:
        key->algid = ECDSA_P256;
        set_object_property(&key->obj, NCRYPT_ALGORITHM_PROPERTY, (BYTE *)BCRYPT_ECDSA_P256_ALGORITHM,
                            sizeof(BCRYPT_ECDSA_P256_ALGORITHM));
        set_object_property(&key->obj, NCRYPT_ALGORITHM_GROUP_PROPERTY, (BYTE *)BCRYPT_ECDSA_ALGORITHM,
                            sizeof(BCRYPT_ECDSA_ALGORITHM));
        break;

    case ECDSA_P384:
        key->algid = ECDSA_P384;
        set_object_property(&key->obj, NCRYPT_ALGORITHM_PROPERTY, (BYTE *)BCRYPT_ECDSA_P384_ALGORITHM,
                            sizeof(BCRYPT_ECDSA_P384_ALGORITHM));
        set_object_property(&key->obj, NCRYPT_ALGORITHM_GROUP_PROPERTY, (BYTE *)BCRYPT_ECDSA_ALGORITHM,
                            sizeof(BCRYPT_ECDSA_ALGORITHM));
        break;

    case ECDSA_P521:
        key->algid = ECDSA_P521;
        set_object_property(&key->obj, NCRYPT_ALGORITHM_PROPERTY, (BYTE *)BCRYPT_ECDSA_P521_ALGORITHM,
                            sizeof(BCRYPT_ECDSA_P521_ALGORITHM));
        set_object_property(&key->obj, NCRYPT_ALGORITHM_GROUP_PROPERTY, (BYTE *)BCRYPT_ECDSA_ALGORITHM,
                            sizeof(BCRYPT_ECDSA_ALGORITHM));
        break;

    default:
        ERR("Invalid algid %#x\n", algid);
        return NULL;
    }

    dw_value = 0;
    set_object_property(&key->obj, NCRYPT_EXPORT_POLICY_PROPERTY, (BYTE *)&dw_value, sizeof(dw_value));
    dw_value = NCRYPT_ALLOW_ALL_USAGES;
    set_object_property(&key->obj, NCRYPT_KEY_USAGE_PROPERTY, (BYTE *)&dw_value, sizeof(dw_value));
    dw_value = 0;
    set_object_property(&key->obj, NCRYPT_KEY_TYPE_PROPERTY, (BYTE *)&dw_value, sizeof(dw_value));
    provider_addref(provider);
    set_object_property(&key->obj, NCRYPT_PROVIDER_HANDLE_PROPERTY, (BYTE *)&provider, sizeof(provider));
    return key;
}

/*
 * Named keys are files in the user's profile (or in ProgramData for machine keys),
 * one per name, encrypted with CryptProtectData. All providers share them, as we
 * don't tell providers apart.
 */

#define KEY_FILE_MAGIC   0x59454b57  /* "WKEY" */
#define KEY_FILE_VERSION 1

struct key_file
{
    DWORD magic;
    DWORD version;
    DWORD algid;
    DWORD bitlen;
    DWORD export_policy;
    DWORD key_usage;
    DWORD name_len;   /* in characters, without a terminating null */
    DWORD blob_len;
    /* followed by the name and the private key blob */
};

static const WCHAR *private_blob_type(enum algid algid)
{
    return algid == RSA ? BCRYPT_RSAFULLPRIVATE_BLOB : BCRYPT_ECCPRIVATE_BLOB;
}

static BCRYPT_ALG_HANDLE get_alg_handle(enum algid algid)
{
    switch (algid)
    {
    case RSA:        return BCRYPT_RSA_ALG_HANDLE;
    case ECDSA_P256: return BCRYPT_ECDSA_P256_ALG_HANDLE;
    case ECDSA_P384: return BCRYPT_ECDSA_P384_ALG_HANDLE;
    case ECDSA_P521: return BCRYPT_ECDSA_P521_ALG_HANDLE;
    default:         return NULL;
    }
}

/* The file is named after a hash of the key name, which may hold any character
 * and is not case sensitive. */
static SECURITY_STATUS get_key_path(const WCHAR *name, BOOL machine, BOOL create_dirs, WCHAR *path)
{
    static const WCHAR *const dirs[] = {L"\\Microsoft", L"\\Crypto", L"\\Keys"};
    UCHAR hash[32];
    WCHAR *lower;
    NTSTATUS status;
    unsigned int i;
    int len;

    len = lstrlenW(name);
    if (!(lower = malloc(len * sizeof(WCHAR)))) return NTE_NO_MEMORY;
    if (!LCMapStringW(LOCALE_INVARIANT, LCMAP_LOWERCASE, name, len, lower, len))
    {
        free(lower);
        return NTE_INVALID_PARAMETER;
    }
    status = BCryptHash(BCRYPT_SHA256_ALG_HANDLE, NULL, 0, (UCHAR *)lower, len * sizeof(WCHAR),
                        hash, sizeof(hash));
    free(lower);
    if (status) return map_ntstatus(status);

    if (FAILED(SHGetFolderPathW(NULL, (machine ? CSIDL_COMMON_APPDATA : CSIDL_APPDATA) | CSIDL_FLAG_CREATE,
                                NULL, SHGFP_TYPE_CURRENT, path)))
        return NTE_FAIL;

    for (i = 0; i < ARRAY_SIZE(dirs); i++)
    {
        lstrcatW(path, dirs[i]);
        if (create_dirs && !CreateDirectoryW(path, NULL) && GetLastError() != ERROR_ALREADY_EXISTS)
            return HRESULT_FROM_WIN32(GetLastError());
    }

    lstrcatW(path, L"\\");
    len = lstrlenW(path);
    for (i = 0; i < sizeof(hash); i++) swprintf(path + len + i * 2, 3, L"%02x", hash[i]);
    return ERROR_SUCCESS;
}

static BOOL key_exists(const WCHAR *name, BOOL machine)
{
    WCHAR path[MAX_PATH + 128];

    if (get_key_path(name, machine, FALSE, path)) return FALSE;
    return GetFileAttributesW(path) != INVALID_FILE_ATTRIBUTES;
}

/* Writes the file next to its final place and then moves it there, so that other
 * processes never read half a key. */
static SECURITY_STATUS write_key_file(const WCHAR *path, const DATA_BLOB *data, BOOL overwrite)
{
    SECURITY_ATTRIBUTES attr = {sizeof(attr)};
    WCHAR tmp[MAX_PATH + 160];
    SECURITY_STATUS ret = ERROR_SUCCESS;
    HANDLE file;
    DWORD written;

    /* The wineserver turns this into the Unix mode of the file. Naming an owner
     * that no token holds is what gives 0600: an entry for the user's own SID
     * would let the Unix group read the key too. */
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"O:ANG:AND:P(A;;FRFWSD;;;AN)", SDDL_REVISION_1,
                                                              &attr.lpSecurityDescriptor, NULL))
        return HRESULT_FROM_WIN32(GetLastError());

    swprintf(tmp, ARRAY_SIZE(tmp), L"%s.%lx.%lx", path, GetCurrentProcessId(), GetCurrentThreadId());
    DeleteFileW(tmp);
    file = CreateFileW(tmp, GENERIC_WRITE, 0, &attr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    LocalFree(attr.lpSecurityDescriptor);
    if (file == INVALID_HANDLE_VALUE) return HRESULT_FROM_WIN32(GetLastError());

    if (!WriteFile(file, data->pbData, data->cbData, &written, NULL) || written != data->cbData)
        ret = NTE_FAIL;
    CloseHandle(file);

    if (!ret && !MoveFileExW(tmp, path, overwrite ? MOVEFILE_REPLACE_EXISTING : 0))
    {
        DWORD error = GetLastError();
        ret = error == ERROR_ALREADY_EXISTS ? NTE_EXISTS : HRESULT_FROM_WIN32(error);
    }
    if (ret) DeleteFileW(tmp);
    return ret;
}

static DWORD get_dword_property(struct key *key, const WCHAR *name)
{
    struct object_property *prop = get_object_property(&key->obj, name);
    DWORD ret = 0;

    if (prop && prop->value_size == sizeof(ret)) memcpy(&ret, prop->value, sizeof(ret));
    return ret;
}

static SECURITY_STATUS save_key(struct key *key)
{
    WCHAR path[MAX_PATH + 128];
    DATA_BLOB plain, encrypted;
    struct key_file *header;
    DWORD name_len = lstrlenW(key->name), blob_len, size;
    SECURITY_STATUS ret;
    NTSTATUS status;
    BYTE *blob;

    if ((ret = get_key_path(key->name, key->machine, TRUE, path))) return ret;

    if ((status = BCryptExportKey(key->handle, NULL, private_blob_type(key->algid), NULL, 0, &blob_len, 0)))
        return map_ntstatus(status);

    size = sizeof(*header) + name_len * sizeof(WCHAR) + blob_len;
    if (!(header = malloc(size))) return NTE_NO_MEMORY;
    blob = (BYTE *)(header + 1) + name_len * sizeof(WCHAR);

    header->magic         = KEY_FILE_MAGIC;
    header->version       = KEY_FILE_VERSION;
    header->algid         = key->algid;
    header->bitlen        = get_dword_property(key, NCRYPT_LENGTH_PROPERTY);
    header->export_policy = get_dword_property(key, NCRYPT_EXPORT_POLICY_PROPERTY);
    header->key_usage     = get_dword_property(key, NCRYPT_KEY_USAGE_PROPERTY);
    header->name_len      = name_len;
    header->blob_len      = blob_len;
    memcpy(header + 1, key->name, name_len * sizeof(WCHAR));

    if (!(status = BCryptExportKey(key->handle, NULL, private_blob_type(key->algid), blob, blob_len,
                                   &header->blob_len, 0)))
    {
        plain.pbData = (BYTE *)header;
        plain.cbData = size;
        if (CryptProtectData(&plain, NULL, NULL, NULL, NULL,
                             CRYPTPROTECT_UI_FORBIDDEN | (key->machine ? CRYPTPROTECT_LOCAL_MACHINE : 0),
                             &encrypted))
        {
            ret = write_key_file(path, &encrypted, key->overwrite);
            LocalFree(encrypted.pbData);
        }
        else ret = HRESULT_FROM_WIN32(GetLastError());
    }
    else ret = map_ntstatus(status);

    SecureZeroMemory(header, size);
    free(header);
    return ret;
}

static SECURITY_STATUS read_key_file(const WCHAR *path, DATA_BLOB *plain)
{
    DATA_BLOB encrypted;
    LARGE_INTEGER size;
    HANDLE file;
    DWORD read;
    BOOL ok;

    file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, NULL);
    if (file == INVALID_HANDLE_VALUE)
    {
        DWORD error = GetLastError();
        if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND) return NTE_BAD_KEYSET;
        return HRESULT_FROM_WIN32(error);
    }

    /* far more than the largest key takes */
    if (!GetFileSizeEx(file, &size) || !size.QuadPart || size.QuadPart > 0x100000)
    {
        CloseHandle(file);
        return NTE_BAD_DATA;
    }
    encrypted.cbData = size.QuadPart;
    if (!(encrypted.pbData = malloc(encrypted.cbData)))
    {
        CloseHandle(file);
        return NTE_NO_MEMORY;
    }
    ok = ReadFile(file, encrypted.pbData, encrypted.cbData, &read, NULL) && read == encrypted.cbData;
    CloseHandle(file);

    if (ok) ok = CryptUnprotectData(&encrypted, NULL, NULL, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN, plain);
    free(encrypted.pbData);
    return ok ? ERROR_SUCCESS : NTE_BAD_DATA;
}


static SECURITY_STATUS load_key(NCRYPT_PROV_HANDLE provider, const WCHAR *name, BOOL machine, struct key **ret_key)
{
    WCHAR path[MAX_PATH + 128];
    const struct key_file *header;
    DATA_BLOB plain;
    SECURITY_STATUS ret;
    NTSTATUS status;
    struct key *key;
    const BYTE *data;
    DWORD value;

    if ((ret = get_key_path(name, machine, FALSE, path))) return ret;
    if ((ret = read_key_file(path, &plain))) return ret;

    header = (const struct key_file *)plain.pbData;
    ret = NTE_BAD_DATA;
    if (plain.cbData < sizeof(*header) || header->magic != KEY_FILE_MAGIC || header->version != KEY_FILE_VERSION ||
        !get_alg_handle(header->algid) || header->name_len > plain.cbData / sizeof(WCHAR) ||
        header->blob_len > plain.cbData ||
        plain.cbData != sizeof(*header) + header->name_len * sizeof(WCHAR) + header->blob_len)
        goto done;
    data = (const BYTE *)(header + 1);
    if (CompareStringOrdinal((const WCHAR *)data, header->name_len, name, -1, TRUE) != CSTR_EQUAL) goto done;

    if (!(key = create_key_object(header->algid, provider)))
    {
        ret = NTE_NO_MEMORY;
        goto done;
    }
    if ((status = BCryptImportKeyPair(get_alg_handle(header->algid), NULL, private_blob_type(header->algid),
                                      &key->handle, (BYTE *)data + header->name_len * sizeof(WCHAR),
                                      header->blob_len, 0)))
    {
        ret = map_ntstatus(status);
        free_object(&key->obj);
        goto done;
    }

    value = header->bitlen;
    set_object_property(&key->obj, NCRYPT_LENGTH_PROPERTY, (BYTE *)&value, sizeof(value));
    set_object_property(&key->obj, BCRYPT_PUBLIC_KEY_LENGTH, (BYTE *)&value, sizeof(value));
    value = header->export_policy;
    set_object_property(&key->obj, NCRYPT_EXPORT_POLICY_PROPERTY, (BYTE *)&value, sizeof(value));
    value = header->key_usage;
    set_object_property(&key->obj, NCRYPT_KEY_USAGE_PROPERTY, (BYTE *)&value, sizeof(value));

    key->machine = machine;
    key->created = TRUE;
    key->finalized = TRUE;
    *ret_key = key;
    ret = ERROR_SUCCESS;

done:
    SecureZeroMemory(plain.pbData, plain.cbData);
    LocalFree(plain.pbData);
    return ret;
}

static BOOL set_key_name(struct key *key, const WCHAR *name)
{
    DWORD size = (lstrlenW(name) + 1) * sizeof(WCHAR);

    if (!(key->name = wcsdup(name))) return FALSE;
    return !set_object_property(&key->obj, NCRYPT_NAME_PROPERTY, (BYTE *)name, size) &&
           !set_object_property(&key->obj, NCRYPT_UNIQUE_NAME_PROPERTY, (BYTE *)name, size);
}

SECURITY_STATUS WINAPI NCryptCreatePersistedKey(NCRYPT_PROV_HANDLE provider, NCRYPT_KEY_HANDLE *handle,
                                                const WCHAR *algid, const WCHAR *name, DWORD keyspec, DWORD flags)
{
    struct key *key;
    DWORD bitlen;
    NTSTATUS status;
    BCRYPT_ALG_HANDLE alg;

    TRACE("(%#Ix, %p, %s, %s, %#lx, %#lx)\n", provider, handle, wine_dbgstr_w(algid), wine_dbgstr_w(name),
          keyspec, flags);

    if (!provider) return NTE_INVALID_HANDLE;
    if (!algid) return HRESULT_FROM_WIN32(RPC_X_NULL_REF_POINTER);
    if (name)
    {
        if (!*name) return NTE_INVALID_PARAMETER;
        if (!(flags & NCRYPT_OVERWRITE_KEY_FLAG) && key_exists(name, !!(flags & NCRYPT_MACHINE_KEY_FLAG)))
            return NTE_EXISTS;
    }

    if (!wcsicmp(algid, BCRYPT_RSA_ALGORITHM))
    {
        if (!(key = create_key_object(RSA, provider))) return NTE_NO_MEMORY;
        alg = BCRYPT_RSA_ALG_HANDLE;
        bitlen = 1024;
    }
    else if (!wcsicmp(algid, BCRYPT_ECDSA_P256_ALGORITHM))
    {
        if (!(key = create_key_object(ECDSA_P256, provider))) return NTE_NO_MEMORY;
        alg = BCRYPT_ECDSA_P256_ALG_HANDLE;
        bitlen = 256;
    }
    else if (!wcsicmp(algid, BCRYPT_ECDSA_P384_ALGORITHM))
    {
        if (!(key = create_key_object(ECDSA_P384, provider))) return NTE_NO_MEMORY;
        alg = BCRYPT_ECDSA_P384_ALG_HANDLE;
        bitlen = 384;
    }
    else if (!wcsicmp(algid, BCRYPT_ECDSA_P521_ALGORITHM))
    {
        if (!(key = create_key_object(ECDSA_P521, provider))) return NTE_NO_MEMORY;
        alg = BCRYPT_ECDSA_P521_ALG_HANDLE;
        bitlen = 521;
    }
    else
    {
        FIXME("Algorithm not handled %s\n", wine_dbgstr_w(algid));
        return NTE_NOT_SUPPORTED;
    }

    if ((status = BCryptGenerateKeyPair(alg, &key->handle, bitlen, 0)))
    {
        free_object(&key->obj);
        return map_ntstatus(status);
    }
    set_object_property(&key->obj, NCRYPT_LENGTH_PROPERTY, (BYTE *)&bitlen, sizeof(bitlen));
    set_object_property(&key->obj, BCRYPT_PUBLIC_KEY_LENGTH, (BYTE *)&bitlen, sizeof(bitlen));

    key->created = TRUE;
    key->machine = !!(flags & NCRYPT_MACHINE_KEY_FLAG);
    key->overwrite = !!(flags & NCRYPT_OVERWRITE_KEY_FLAG);
    if (name && !set_key_name(key, name))
    {
        NCryptFreeObject((NCRYPT_HANDLE)key);
        return NTE_NO_MEMORY;
    }

    *handle = (NCRYPT_KEY_HANDLE)key;
    return ERROR_SUCCESS;
}

SECURITY_STATUS WINAPI NCryptDecrypt(NCRYPT_KEY_HANDLE handle, BYTE *input, DWORD insize, void *padding, BYTE *output,
                                     DWORD outsize, DWORD *result, DWORD flags)
{
    struct key *key = (struct key *)handle;
    NTSTATUS status;

    TRACE("(%#Ix, %p, %lu, %p, %p, %lu, %p, %#lx)\n", handle, input, insize, padding, output, outsize, result, flags);

    if (key->obj.type != KEY) return NTE_INVALID_HANDLE;

    status = BCryptDecrypt(key->handle, input, insize, padding, NULL, 0, output, outsize, result, flags);
    return map_ntstatus(status);
}

SECURITY_STATUS WINAPI NCryptDeleteKey(NCRYPT_KEY_HANDLE handle, DWORD flags)
{
    struct key *key = (struct key *)handle;
    WCHAR path[MAX_PATH + 128];
    SECURITY_STATUS ret;

    TRACE("(%#Ix, %#lx)\n", handle, flags);

    if (!key || key->obj.type != KEY) return NTE_INVALID_HANDLE;
    if (flags & ~NCRYPT_SILENT_FLAG) return NTE_BAD_FLAGS;

    /* A key that was never finalized has nothing stored, and a key of the same
     * name that is stored is not this one. */
    if (key->name && key->finalized)
    {
        if ((ret = get_key_path(key->name, key->machine, FALSE, path))) return ret;
        if (!DeleteFileW(path))
        {
            DWORD error = GetLastError();
            if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND) return NTE_BAD_KEYSET;
            return HRESULT_FROM_WIN32(error);
        }
    }
    return NCryptFreeObject(handle);
}

SECURITY_STATUS WINAPI NCryptEncrypt(NCRYPT_KEY_HANDLE handle, BYTE *input, DWORD insize, void *padding, BYTE *output,
                                     DWORD outsize, DWORD *result, DWORD flags)
{
    struct key *key = (struct key *)handle;
    NTSTATUS status;

    TRACE("(%#Ix, %p, %lu, %p, %p, %lu, %p, %#lx)\n", handle, input, insize, padding, output, outsize, result, flags);

    if (flags & ~(NCRYPT_NO_PADDING_FLAG | NCRYPT_PAD_OAEP_FLAG | NCRYPT_PAD_PKCS1_FLAG | NCRYPT_SILENT_FLAG))
    {
        FIXME("Flags %lx not supported\n", flags);
        return NTE_BAD_FLAGS;
    }
    if (key->obj.type != KEY) return NTE_INVALID_HANDLE;

    status = BCryptEncrypt(key->handle, input, insize, padding, NULL, 0, output, outsize, result, flags);
    return map_ntstatus(status);
}

SECURITY_STATUS WINAPI NCryptEnumAlgorithms(NCRYPT_PROV_HANDLE provider, DWORD alg_ops,
                                            DWORD *alg_count, NCryptAlgorithmName **alg_list, DWORD flags)
{
    FIXME("(%#Ix, %#lx, %p, %p, %#lx): stub\n", provider, alg_ops, alg_count, alg_list, flags);
    return NTE_NOT_SUPPORTED;
}

SECURITY_STATUS WINAPI NCryptEnumKeys(NCRYPT_PROV_HANDLE provider, const WCHAR *scope,
                                      NCryptKeyName **key_name, PVOID *enum_state, DWORD flags)
{
    FIXME("(%#Ix, %p, %p, %p, %#lx): stub\n", provider, scope, key_name, enum_state, flags);
    return NTE_NOT_SUPPORTED;
}

SECURITY_STATUS WINAPI NCryptFinalizeKey(NCRYPT_KEY_HANDLE handle, DWORD flags)
{
    struct key *key = (struct key *)handle;
    DWORD key_length;
    struct object_property *prop;
    NTSTATUS status;

    TRACE("(%#Ix, %#lx)\n", handle, flags);

    if (!key || key->obj.type != KEY) return NTE_INVALID_HANDLE;

    if (!(prop = get_object_property(&key->obj, NCRYPT_LENGTH_PROPERTY))) return NTE_INVALID_HANDLE;
    key_length = *(DWORD *)prop->value;
    status = BCryptSetProperty(key->handle, BCRYPT_KEY_LENGTH, (UCHAR *)&key_length, sizeof(key_length), 0);
    if (status != STATUS_SUCCESS)
    {
        ERR("Error setting key length property\n");
        return map_ntstatus(status);
    }

    status = BCryptFinalizeKeyPair(key->handle, 0);
    if (status != STATUS_SUCCESS)
    {
        ERR("Error finalizing key pair\n");
        return map_ntstatus(status);
    }

    if (key->name)
    {
        SECURITY_STATUS ret = save_key(key);
        if (ret) return ret;
    }
    key->finalized = TRUE;
    return ERROR_SUCCESS;
}

SECURITY_STATUS WINAPI NCryptFreeBuffer(PVOID buf)
{
    FIXME("(%p): stub\n", buf);
    return NTE_NOT_SUPPORTED;
}

SECURITY_STATUS WINAPI NCryptFreeObject(NCRYPT_HANDLE handle)
{
    struct object *object = (struct object *)handle;
    SECURITY_STATUS ret = STATUS_SUCCESS;

    TRACE("(%#Ix)\n", handle);

    if (!object)
    {
        WARN("invalid handle %#Ix\n", handle);
        return NTE_INVALID_HANDLE;
    }

    switch (object->type)
    {
    case KEY:
    {
        struct key *key = (struct key *)object;
        if ((ret = map_ntstatus( BCryptDestroyKey(key->handle) ))) return ret;
        break;
    }
    case PROVIDER:
        if (InterlockedDecrement(&object->refs)) return 0;
        break;

    default:
        WARN("invalid handle %#Ix\n", handle);
        return NTE_INVALID_HANDLE;
    }

    free_object(object);
    return ret;
}

SECURITY_STATUS WINAPI NCryptGetProperty(NCRYPT_HANDLE handle, const WCHAR *name, BYTE *output,
                                         DWORD outsize, DWORD *result, DWORD flags)
{
    struct object *object = (struct object *)handle;
    const struct object_property *property;

    TRACE("(%#Ix, %s, %p, %lu, %p, %#lx)\n", handle, wine_dbgstr_w(name), output, outsize, result, flags);
    if (flags) FIXME("flags %#lx not supported\n", flags);

    if (!object) return NTE_INVALID_HANDLE;
    if (!(property = get_object_property(object, name))) return NTE_INVALID_PARAMETER;

    *result = property->value_size;
    if (!output) return ERROR_SUCCESS;
    if (outsize < property->value_size) return NTE_BUFFER_TOO_SMALL;

    memcpy(output, property->value, property->value_size);
    if (!wcscmp(name, NCRYPT_PROVIDER_HANDLE_PROPERTY))
        provider_addref(*(NCRYPT_PROV_HANDLE*)property->value);
    return ERROR_SUCCESS;
}

SECURITY_STATUS WINAPI NCryptImportKey(NCRYPT_PROV_HANDLE provider, NCRYPT_KEY_HANDLE decrypt_key,
                                       const WCHAR *type, NCryptBufferDesc *params, NCRYPT_KEY_HANDLE *handle,
                                       BYTE *data, DWORD datasize, DWORD flags)
{
    BCRYPT_KEY_BLOB *header = (BCRYPT_KEY_BLOB *)data;
    struct key *key;
    NTSTATUS status;
    ULONG bitlen, i;
    BCRYPT_ALG_HANDLE alg;

    TRACE("(%#Ix, %#Ix, %s, %p, %p, %p, %lu, %#lx)\n", provider, decrypt_key, wine_dbgstr_w(type),
          params, handle, data, datasize, flags);

    if (decrypt_key)
    {
        FIXME("Key blob decryption not implemented\n");
        return NTE_NOT_SUPPORTED;
    }
    if (params)
    {
        for (i = 0; i < params->cBuffers; i++)
            FIXME("unsupported parameter %lu\n", params->pBuffers[i].BufferType);
    }
    if (flags == NCRYPT_SILENT_FLAG)
    {
        FIXME("Silent flag not implemented\n");
    }
    else if (flags)
    {
        WARN("Invalid flags %#lx\n", flags);
        return NTE_BAD_FLAGS;
    }
    if (!header) return NTE_INVALID_PARAMETER;

    switch (header->Magic)
    {
    case BCRYPT_RSAFULLPRIVATE_MAGIC:
    case BCRYPT_RSAPRIVATE_MAGIC:
    case BCRYPT_RSAPUBLIC_MAGIC:
    {
        BCRYPT_RSAKEY_BLOB *rsablob = (BCRYPT_RSAKEY_BLOB *)data;
        if (!(key = create_key_object(RSA, provider))) return NTE_NO_MEMORY;
        alg = BCRYPT_RSA_ALG_HANDLE;
        bitlen = rsablob->BitLength;
        break;
    }
    case BCRYPT_ECDSA_PUBLIC_P256_MAGIC:
    case BCRYPT_ECDSA_PRIVATE_P256_MAGIC:
    {
        if (!(key = create_key_object(ECDSA_P256, provider))) return NTE_NO_MEMORY;
        alg = BCRYPT_ECDSA_P256_ALG_HANDLE;
        bitlen = 256;
        break;
    }
    case BCRYPT_ECDSA_PUBLIC_P384_MAGIC:
    case BCRYPT_ECDSA_PRIVATE_P384_MAGIC:
    {
        if (!(key = create_key_object(ECDSA_P384, provider))) return NTE_NO_MEMORY;
        alg = BCRYPT_ECDSA_P384_ALG_HANDLE;
        bitlen = 384;
        break;
    }
    case BCRYPT_ECDSA_PUBLIC_P521_MAGIC:
    case BCRYPT_ECDSA_PRIVATE_P521_MAGIC:
    {
        if (!(key = create_key_object(ECDSA_P521, provider))) return NTE_NO_MEMORY;
        alg = BCRYPT_ECDSA_P521_ALG_HANDLE;
        bitlen = 521;
        break;
    }
    default:
        FIXME("Unhandled key magic %#lx\n", header->Magic);
        return NTE_INVALID_PARAMETER;
    }

    if ((status = BCryptImportKeyPair(alg, NULL, type, &key->handle, data, datasize, 0)))
    {
        free(key);
        return map_ntstatus(status);
    }

    set_object_property(&key->obj, NCRYPT_LENGTH_PROPERTY, (BYTE *)&bitlen, sizeof(bitlen));
    set_object_property(&key->obj, BCRYPT_PUBLIC_KEY_LENGTH, (BYTE *)&bitlen, sizeof(bitlen));

    *handle = (NCRYPT_KEY_HANDLE)key;
    return ERROR_SUCCESS;
}

SECURITY_STATUS WINAPI NCryptExportKey(NCRYPT_KEY_HANDLE handle, NCRYPT_KEY_HANDLE encrypt_key, const WCHAR *type,
                                       NCryptBufferDesc *params, BYTE *output, DWORD output_len, DWORD *ret_len,
                                       DWORD flags)
{
    struct key *key = (struct key *)handle;

    TRACE("(%#Ix, %#Ix, %s, %p, %p, %lu, %p, %#lx)\n", handle, encrypt_key, wine_dbgstr_w(type), params, output,
          output_len, ret_len, flags);

    if (encrypt_key)
    {
        FIXME("Key blob encryption not implemented\n");
        return NTE_NOT_SUPPORTED;
    }
    if (params)
    {
        FIXME("Parameter information not implemented\n");
        return NTE_NOT_SUPPORTED;
    }
    if (flags == NCRYPT_SILENT_FLAG)
    {
        FIXME("Silent flag not implemented\n");
    }

    if (key->created && type && wcscmp(type, BCRYPT_PUBLIC_KEY_BLOB) && wcscmp(type, BCRYPT_ECCPUBLIC_BLOB) &&
        wcscmp(type, BCRYPT_RSAPUBLIC_BLOB) && wcscmp(type, LEGACY_RSAPUBLIC_BLOB) &&
        !(get_dword_property(key, NCRYPT_EXPORT_POLICY_PROPERTY) & NCRYPT_ALLOW_PLAINTEXT_EXPORT_FLAG))
        return NTE_NOT_SUPPORTED;

    return map_ntstatus(BCryptExportKey(key->handle, NULL, type, output, output_len, ret_len, 0));
}

SECURITY_STATUS WINAPI NCryptIsAlgSupported(NCRYPT_PROV_HANDLE provider, const WCHAR *algid, DWORD flags)
{
    static const ULONG supported = BCRYPT_CIPHER_OPERATION |\
                                   BCRYPT_ASYMMETRIC_ENCRYPTION_OPERATION |\
                                   BCRYPT_SIGNATURE_OPERATION |\
                                   BCRYPT_SECRET_AGREEMENT_OPERATION;
    BCRYPT_ALGORITHM_IDENTIFIER *list;
    ULONG i, count;
    NTSTATUS status;

    TRACE("(%#Ix, %s, %#lx)\n", provider, wine_dbgstr_w(algid), flags);

    if (!provider) return NTE_INVALID_HANDLE;
    if (!algid) return HRESULT_FROM_WIN32(RPC_X_NULL_REF_POINTER);
    if (flags == NCRYPT_SILENT_FLAG)
    {
        FIXME("Silent flag not implemented\n");
    }
    else if (flags)
    {
        WARN("Invalid flags %#lx\n", flags);
        return NTE_BAD_FLAGS;
    }
    if (!lstrcmpiW(BCRYPT_RSA_SIGN_ALGORITHM, algid)) return NTE_NOT_SUPPORTED;

    status = BCryptEnumAlgorithms(supported, &count, &list, 0);
    if (status != STATUS_SUCCESS)
    {
        ERR("Error retrieving algorithm list %#lx\n", status);
        return map_ntstatus(status);
    }

    status = STATUS_NOT_SUPPORTED;
    for (i = 0; i < count; i++)
    {
        if (!lstrcmpiW(list[i].pszName, algid))
        {
            status = STATUS_SUCCESS;
            break;
        }
    }

    BCryptFreeBuffer(list);
    return map_ntstatus(status);
}

BOOL WINAPI NCryptIsKeyHandle(NCRYPT_KEY_HANDLE hKey)
{
    FIXME("(%#Ix): stub\n", hKey);
    return FALSE;
}

SECURITY_STATUS WINAPI NCryptOpenKey(NCRYPT_PROV_HANDLE provider, NCRYPT_KEY_HANDLE *handle,
                                     const WCHAR *name, DWORD keyspec, DWORD flags)
{
    struct key *key;
    SECURITY_STATUS ret;

    TRACE("(%#Ix, %p, %s, %#lx, %#lx)\n", provider, handle, wine_dbgstr_w(name), keyspec, flags);

    if (!provider) return NTE_INVALID_HANDLE;
    if (!handle || !name || !*name) return NTE_INVALID_PARAMETER;
    if (flags & ~(NCRYPT_MACHINE_KEY_FLAG | NCRYPT_SILENT_FLAG)) return NTE_BAD_FLAGS;

    if ((ret = load_key(provider, name, !!(flags & NCRYPT_MACHINE_KEY_FLAG), &key))) return ret;
    if (!set_key_name(key, name))
    {
        NCryptFreeObject((NCRYPT_HANDLE)key);
        return NTE_NO_MEMORY;
    }
    *handle = (NCRYPT_KEY_HANDLE)key;
    return ERROR_SUCCESS;
}

SECURITY_STATUS WINAPI NCryptOpenStorageProvider(NCRYPT_PROV_HANDLE *handle, const WCHAR *name, DWORD flags)
{
    struct provider *provider;

    FIXME("(%p, %s, %#lx): stub\n", handle, wine_dbgstr_w(name), flags);

    if (!(provider = allocate_provider()))
    {
        ERR("Error allocating memory.\n");
        return NTE_NO_MEMORY;
    }
    *handle = (NCRYPT_PROV_HANDLE)provider;
    return ERROR_SUCCESS;
}

SECURITY_STATUS WINAPI NCryptSetProperty(NCRYPT_HANDLE handle, const WCHAR *name, BYTE *input, DWORD insize, DWORD flags)
{
    struct object *object = (struct object *)handle;

    TRACE("(%#Ix, %s, %p, %lu, %#lx)\n", handle, wine_dbgstr_w(name), input, insize, flags);
    if (flags) FIXME("flags %#lx not supported\n", flags);

    if (!object) return NTE_INVALID_HANDLE;
    if (!wcscmp(name, NCRYPT_PROVIDER_HANDLE_PROPERTY)) return NTE_NOT_SUPPORTED;
    /* what is stored with a named key is fixed once it is stored */
    if (object->type == KEY && ((struct key *)object)->name && ((struct key *)object)->finalized &&
        (!wcscmp(name, NCRYPT_EXPORT_POLICY_PROPERTY) || !wcscmp(name, NCRYPT_KEY_USAGE_PROPERTY) ||
         !wcscmp(name, NCRYPT_LENGTH_PROPERTY)))
        return NTE_NOT_SUPPORTED;
    return set_object_property(object, name, input, insize);
}

SECURITY_STATUS WINAPI NCryptSignHash(NCRYPT_KEY_HANDLE handle, void *padding, BYTE *value, DWORD value_len,
                                      BYTE *sig, DWORD sig_len, DWORD *ret_len, DWORD flags)
{
    struct key *key = (struct key *)handle;

    TRACE("(%#Ix, %p, %p, %lu, %p, %lu, %#lx)\n", handle, padding, value, value_len, sig, sig_len, flags);
    if (flags & NCRYPT_SILENT_FLAG) FIXME("Silent flag not implemented\n");

    if (!key || key->obj.type != KEY) return NTE_INVALID_HANDLE;

    return map_ntstatus(BCryptSignHash(key->handle, padding, value, value_len, sig, sig_len, ret_len,
                                       flags & ~NCRYPT_SILENT_FLAG));
}

SECURITY_STATUS WINAPI NCryptVerifySignature(NCRYPT_KEY_HANDLE handle, void *padding, BYTE *hash, DWORD hash_size,
                                             BYTE *signature, DWORD signature_size, DWORD flags)
{
    struct key *key = (struct key *)handle;

    TRACE("(%#Ix, %p, %p, %lu, %p, %lu, %#lx)\n", handle, padding, hash, hash_size, signature,
          signature_size, flags);

    if (!hash_size || !signature_size) return NTE_INVALID_PARAMETER;
    if (!hash || !signature) return HRESULT_FROM_WIN32(RPC_X_NULL_REF_POINTER);
    if (!handle || key->obj.type != KEY) return NTE_INVALID_HANDLE;

    if (key->algid < RSA)
    {
        FIXME("Symmetric keys not supported.\n");
        return NTE_NOT_SUPPORTED;
    }

    return map_ntstatus(BCryptVerifySignature(key->handle, padding, hash, hash_size, signature, signature_size, flags));
}
