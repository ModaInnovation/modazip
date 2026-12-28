#include "CZipWriter.h"
#include <time.h>
#include <sys/stat.h>
// ZipArchive 2.6.0 exposes the Objective-C API through SSZipArchive/include.
// Use its bundled minizip-ng headers for streaming from validated descriptors.
#include <../minizip/mz_compat.h>
#include <../minizip/mz_zip.h>

void *mzCreateZIP(const char *path) {
    return zipOpen(path, APPEND_STATUS_CREATE);
}

int mzBeginEntry(void *zip, const char *path, int64_t size, bool directory, bool encrypted, const char *password) {
    if (encrypted && (!password || !*password)) return MZ_PASSWORD_ERROR;
    mz_zip_file entry = {0};
    entry.filename = path;
    entry.version_madeby = (3 << 8) | 51;
    entry.flag = MZ_ZIP_FLAG_UTF8 | MZ_ZIP_FLAG_DATA_DESCRIPTOR;
    entry.modified_date = time(NULL);
    entry.external_fa = (uint32_t)(directory ? S_IFDIR | 0700 : S_IFREG | 0600) << 16;
    entry.uncompressed_size = size;
    entry.zip64 = MZ_ZIP64_DISABLE;
    if (!directory) {
        entry.compression_method = MZ_COMPRESS_METHOD_DEFLATE;
        if (encrypted) {
            entry.aes_version = MZ_AES_VERSION;
            entry.aes_encryption_mode = MZ_AES_ENCRYPTION_MODE_256;
        }
    }
    return mz_zip_entry_write_open(zipGetHandle_MZ(zip), &entry, 6, 0, directory ? NULL : password);
}

int mzWriteBytes(void *zip, const void *bytes, uint32_t count) {
    return zipWriteInFileInZip(zip, bytes, count);
}

int mzEndEntry(void *zip) {
    return zipCloseFileInZip(zip);
}

int mzFinishZIP(void *zip) {
    return zipClose(zip, NULL);
}
