//
//  TarGzExtract.c
//  ePhone
//
//  Pure C streaming tar.gz reader. It handles ustar names, GNU long names,
//  PAX path records and GNU sparse 1.0 files, checks tar header checksums and
//  the gzip CRC/trailer, rejects unsafe paths and writes regular files straight
//  to disk.
//

#if !defined(_FILE_OFFSET_BITS)
#define _FILE_OFFSET_BITS 64
#endif

#include "TarGzExtract.h"

#include <errno.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include <zlib.h>

#if defined(__linux__)
#include <sys/vfs.h>
#else
#include <sys/mount.h>
#endif

static void ephoneTarSetError(char *buffer, size_t size, const char *message) {
    if (buffer == NULL || size == 0) {
        return;
    }
    snprintf(buffer, size, "%s", message ? message : "The tar.gz archive could not be read.");
}

static void ephoneTarSetErrorFormat(char *buffer, size_t size, const char *format, ...) {
    if (buffer == NULL || size == 0) {
        return;
    }
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(buffer, size, format, arguments);
    va_end(arguments);
}

/// Sets the error for a failed file write. Full-disk errors get the same
/// clear message everywhere; other errors use `action` and the system text.
static void ephoneTarSetWriteError(char *errorBuffer, size_t errorBufferSize,
                                   int code, const char *action) {
    if (code == ENOSPC || code == EDQUOT) {
        ephoneTarSetError(errorBuffer, errorBufferSize,
                          "Not enough free space to unpack the image. Free some space and try again.");
    } else if (code != 0) {
        ephoneTarSetErrorFormat(errorBuffer, errorBufferSize, "%s: %s", action, strerror(code));
    } else {
        ephoneTarSetError(errorBuffer, errorBufferSize, action);
    }
}

static int ephoneTarReadExact(gzFile file, uint8_t *buffer, size_t length, size_t *readOut) {
    size_t total = 0;
    while (total < length) {
        size_t remaining = length - total;
        unsigned int chunk = (unsigned int)(remaining < 262144 ? remaining : 262144);
        int got = gzread(file, buffer + total, chunk);
        if (got < 0) {
            return -1;
        }
        if (got == 0) {
            break;
        }
        total += (size_t)got;
    }
    *readOut = total;
    return 0;
}

static int ephoneTarCancelled(const volatile int *cancelFlag) {
    return cancelFlag != NULL && *cancelFlag != 0;
}

static int ephoneTarSkip(gzFile file, uint64_t length, const volatile int *cancelFlag,
                         char *errorBuffer, size_t errorBufferSize) {
    if (ephoneTarCancelled(cancelFlag)) {
        ephoneTarSetError(errorBuffer, errorBufferSize, "Cancelled.");
        return -1;
    }
    if (length == 0) {
        return 0;
    }
    uint8_t *scratch = malloc(65536);
    if (scratch == NULL) {
        ephoneTarSetError(errorBuffer, errorBufferSize, "Out of memory while unpacking the archive.");
        return -1;
    }
    uint64_t remaining = length;
    int failed = 0;
    while (remaining > 0) {
        if (ephoneTarCancelled(cancelFlag)) {
            ephoneTarSetError(errorBuffer, errorBufferSize, "Cancelled.");
            failed = 1;
            break;
        }
        size_t wanted = (size_t)(remaining < 65536 ? remaining : 65536);
        size_t got = 0;
        if (ephoneTarReadExact(file, scratch, wanted, &got) != 0 || got != wanted) {
            ephoneTarSetError(errorBuffer, errorBufferSize, "The tar.gz archive is damaged or truncated.");
            failed = 1;
            break;
        }
        remaining -= wanted;
    }
    free(scratch);
    return failed ? -1 : 0;
}

/// Copies `length` bytes from the gzip stream to `output`, checking cancel
/// and disk-full errors. Returns 0 on success and -1 on failure.
static int ephoneTarCopyData(gzFile file,
                             FILE *output,
                             uint64_t length,
                             uint8_t *buffer,
                             const volatile int *cancelFlag,
                             char *errorBuffer,
                             size_t errorBufferSize) {
    uint64_t remaining = length;
    while (remaining > 0) {
        if (ephoneTarCancelled(cancelFlag)) {
            ephoneTarSetError(errorBuffer, errorBufferSize, "Cancelled.");
            return -1;
        }
        size_t wanted = (size_t)(remaining < 262144 ? remaining : 262144);
        size_t received = 0;
        if (ephoneTarReadExact(file, buffer, wanted, &received) != 0 || received != wanted) {
            ephoneTarSetError(errorBuffer, errorBufferSize,
                              "The tar.gz archive is damaged or truncated.");
            return -1;
        }
        errno = 0;
        if (fwrite(buffer, 1, wanted, output) != wanted) {
            ephoneTarSetWriteError(errorBuffer, errorBufferSize, errno,
                                   "Cannot write the extracted file");
            return -1;
        }
        remaining -= wanted;
    }
    return 0;
}

static int ephoneTarParseNumber(const unsigned char *field, size_t length, uint64_t *value) {
    if (length == 0) {
        return -1;
    }
    // GNU base-256 form for large sizes.
    if (field[0] & 0x80) {
        // Negative values are invalid. Reject anything over 63 bits so the
        // later size + padding arithmetic cannot wrap.
        if (field[0] & 0x40) {
            return -1;
        }
        uint64_t result = (uint64_t)(field[0] & 0x3F);
        for (size_t i = 1; i < length; i++) {
            if (result > 0x00FFFFFFFFFFFFFFull) {
                return -1;
            }
            result = (result << 8) | field[i];
        }
        if (result > 0x7FFFFFFFFFFFFFFFull) {
            return -1;
        }
        *value = result;
        return 0;
    }
    size_t i = 0;
    while (i < length && (field[i] == ' ' || field[i] == '\0')) {
        i++;
    }
    uint64_t result = 0;
    int sawDigit = 0;
    while (i < length && field[i] >= '0' && field[i] <= '7') {
        if (result > 0x1FFFFFFFFFFFFFFFull) {
            return -1;
        }
        result = (result << 3) | (uint64_t)(field[i] - '0');
        sawDigit = 1;
        i++;
    }
    if (!sawDigit) {
        return -1;
    }
    *value = result;
    return 0;
}

static int ephoneTarChecksumOK(const unsigned char *header) {
    uint64_t stored = 0;
    if (ephoneTarParseNumber(header + 148, 8, &stored) != 0) {
        return 0;
    }
    uint64_t sum = 0;
    for (int i = 0; i < 512; i++) {
        sum += (i >= 148 && i < 156) ? (uint64_t)' ' : (uint64_t)header[i];
    }
    return sum == stored;
}

static int ephoneTarHeaderIsZero(const unsigned char *header) {
    for (int i = 0; i < 512; i++) {
        if (header[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/// Joins `destinationPath` and the archive path. Rejects absolute paths and
/// any ".." component. Returns 0 on success.
static int ephoneTarSafePath(const char *archivePath,
                             const char *destinationPath,
                             char *output,
                             size_t outputSize) {
    if (archivePath == NULL || archivePath[0] == '\0') {
        return -1;
    }
    if (archivePath[0] == '/' || strchr(archivePath, '\\') != NULL) {
        return -1;
    }
    size_t length = strlen(destinationPath);
    if (length == 0 || length + 1 >= outputSize) {
        return -1;
    }
    memcpy(output, destinationPath, length + 1);
    while (length > 1 && output[length - 1] == '/') {
        output[--length] = '\0';
    }

    const char *cursor = archivePath;
    while (*cursor != '\0') {
        const char *slash = strchr(cursor, '/');
        size_t componentLength = slash ? (size_t)(slash - cursor) : strlen(cursor);
        if (componentLength == 0 || (componentLength == 1 && cursor[0] == '.')) {
            if (slash == NULL) {
                break;
            }
            cursor = slash + 1;
            continue;
        }
        if (componentLength == 2 && cursor[0] == '.' && cursor[1] == '.') {
            return -1;
        }
        if (length + 1 + componentLength + 1 > outputSize) {
            return -1;
        }
        output[length++] = '/';
        memcpy(output + length, cursor, componentLength);
        length += componentLength;
        output[length] = '\0';
        if (slash == NULL) {
            break;
        }
        cursor = slash + 1;
    }
    return 0;
}

static void ephoneTarCopyField(char *output, size_t outputSize, const unsigned char *field, size_t fieldLength) {
    size_t length = 0;
    while (length < fieldLength && field[length] != '\0') {
        length++;
    }
    while (length > 0 && (field[length - 1] == ' ' || field[length - 1] == '\n')) {
        length--;
    }
    if (length >= outputSize) {
        length = outputSize - 1;
    }
    memcpy(output, field, length);
    output[length] = '\0';
}

static int ephoneTarMakeDirectories(const char *path) {
    char scratch[4096];
    size_t length = strlen(path);
    if (length == 0 || length >= sizeof(scratch)) {
        return -1;
    }
    memcpy(scratch, path, length + 1);
    for (size_t i = 1; i <= length; i++) {
        if (scratch[i] == '/' || scratch[i] == '\0') {
            char saved = scratch[i];
            scratch[i] = '\0';
            if (scratch[0] != '\0') {
                if (mkdir(scratch, 0755) != 0 && errno != EEXIST) {
                    return -1;
                }
            }
            scratch[i] = saved;
        }
    }
    return 0;
}

/// Writes a parent folder for a file path, without creating the file itself.
static int ephoneTarMakeParents(const char *path) {
    char scratch[4096];
    size_t length = strlen(path);
    if (length == 0 || length >= sizeof(scratch)) {
        return -1;
    }
    memcpy(scratch, path, length + 1);
    char *lastSlash = strrchr(scratch, '/');
    if (lastSlash == NULL || lastSlash == scratch) {
        return 0;
    }
    *lastSlash = '\0';
    return ephoneTarMakeDirectories(scratch);
}

static int ephoneTarHasSpace(const char *folder, uint64_t bytes) {
    struct statfs info;
    if (statfs(folder, &info) != 0) {
        return 1;
    }
    uint64_t available = (uint64_t)info.f_bavail * (uint64_t)info.f_bsize;
    return bytes <= available;
}

typedef struct {
    char *path;
    char *sparseName;
    int sawSparse;
    int hasSparseMajor;
    int sparseMajor;
    int hasSparseMinor;
    int sparseMinor;
    int hasSparseRealSize;
    uint64_t sparseRealSize;
    int unsupportedSparse;
} EphonePaxInfo;

static void ephoneTarFreePaxInfo(EphonePaxInfo *info) {
    if (info == NULL) {
        return;
    }
    free(info->path);
    free(info->sparseName);
    info->path = NULL;
    info->sparseName = NULL;
}

static int ephoneTarParseDecimalText(const char *text, size_t length, uint64_t *value) {
    if (length == 0 || length > 20) {
        return -1;
    }
    uint64_t result = 0;
    for (size_t i = 0; i < length; i++) {
        if (text[i] < '0' || text[i] > '9') {
            return -1;
        }
        uint64_t digit = (uint64_t)(text[i] - '0');
        if (result > (0xFFFFFFFFFFFFFFFFull - digit) / 10) {
            return -1;
        }
        result = result * 10 + digit;
    }
    *value = result;
    return 0;
}

static int ephoneTarPaxCopyValue(const char *value, size_t length, char **target) {
    char *copy = malloc(length + 1);
    if (copy == NULL) {
        return -1;
    }
    memcpy(copy, value, length);
    copy[length] = '\0';
    free(*target);
    *target = copy;
    return 0;
}

static int ephoneTarPaxField(const char *record, size_t recordLength,
                             const char *key, const char **value, size_t *valueLength) {
    size_t keyLength = strlen(key);
    if (recordLength < keyLength || strncmp(record, key, keyLength) != 0) {
        return 0;
    }
    *value = record + keyLength;
    *valueLength = recordLength - keyLength;
    return 1;
}

/// Parses a PAX extended header. Returns 0 on success, -1 when the header is
/// malformed and -2 when memory runs out. `info` must be zeroed by the caller
/// and freed with ephoneTarFreePaxInfo().
static int ephoneTarParsePax(const uint8_t *data, size_t size, EphonePaxInfo *info) {
    memset(info, 0, sizeof(*info));
    size_t position = 0;
    while (position < size) {
        size_t length = 0;
        size_t digits = 0;
        while (position + digits < size && data[position + digits] >= '0' && data[position + digits] <= '9') {
            length = length * 10 + (size_t)(data[position + digits] - '0');
            digits++;
            if (length > 1000000) {
                ephoneTarFreePaxInfo(info);
                return -1;
            }
        }
        if (digits == 0 || length <= digits + 1 || length > size - position) {
            ephoneTarFreePaxInfo(info);
            return -1;
        }
        if (data[position + digits] != ' ') {
            ephoneTarFreePaxInfo(info);
            return -1;
        }
        const char *record = (const char *)(data + position + digits + 1);
        size_t recordLength = length - digits - 1;
        if (recordLength > 0 && record[recordLength - 1] == '\n') {
            recordLength--;
        }
        const char *value = NULL;
        size_t valueLength = 0;
        if (ephoneTarPaxField(record, recordLength, "path=", &value, &valueLength)) {
            if (ephoneTarPaxCopyValue(value, valueLength, &info->path) != 0) {
                ephoneTarFreePaxInfo(info);
                return -2;
            }
        } else if (ephoneTarPaxField(record, recordLength, "GNU.sparse.major=", &value, &valueLength)) {
            uint64_t number = 0;
            if (ephoneTarParseDecimalText(value, valueLength, &number) != 0 || number > 1000) {
                ephoneTarFreePaxInfo(info);
                return -1;
            }
            info->sawSparse = 1;
            info->hasSparseMajor = 1;
            info->sparseMajor = (int)number;
        } else if (ephoneTarPaxField(record, recordLength, "GNU.sparse.minor=", &value, &valueLength)) {
            uint64_t number = 0;
            if (ephoneTarParseDecimalText(value, valueLength, &number) != 0 || number > 1000) {
                ephoneTarFreePaxInfo(info);
                return -1;
            }
            info->sawSparse = 1;
            info->hasSparseMinor = 1;
            info->sparseMinor = (int)number;
        } else if (ephoneTarPaxField(record, recordLength, "GNU.sparse.name=", &value, &valueLength)) {
            info->sawSparse = 1;
            if (ephoneTarPaxCopyValue(value, valueLength, &info->sparseName) != 0) {
                ephoneTarFreePaxInfo(info);
                return -2;
            }
        } else if (ephoneTarPaxField(record, recordLength, "GNU.sparse.realsize=", &value, &valueLength)) {
            uint64_t number = 0;
            if (ephoneTarParseDecimalText(value, valueLength, &number) != 0) {
                ephoneTarFreePaxInfo(info);
                return -1;
            }
            info->sawSparse = 1;
            info->hasSparseRealSize = 1;
            info->sparseRealSize = number;
        } else if (recordLength >= 11 && strncmp(record, "GNU.sparse.", 11) == 0) {
            // GNU sparse 0.0/0.1 keys (size, numblocks, map, offset, numbytes)
            // use a different body layout that this extractor does not write.
            info->sawSparse = 1;
            info->unsupportedSparse = 1;
        }
        position += length;
    }
    return 0;
}

/// Buffered reader for the text map at the start of a GNU sparse 1.0 member.
typedef struct {
    gzFile file;
    uint64_t remaining;
    uint64_t consumed;
    uint8_t buffer[512];
    size_t start;
    size_t end;
    int failed;
} EphoneTarMapReader;

static int ephoneTarMapFill(EphoneTarMapReader *reader) {
    if (reader->failed) {
        return -1;
    }
    if (reader->start < reader->end) {
        return 0;
    }
    if (reader->remaining == 0) {
        return -1;
    }
    size_t wanted = (size_t)(reader->remaining < sizeof(reader->buffer)
                             ? reader->remaining : sizeof(reader->buffer));
    size_t got = 0;
    if (ephoneTarReadExact(reader->file, reader->buffer, wanted, &got) != 0 || got != wanted) {
        reader->failed = 1;
        return -1;
    }
    reader->remaining -= wanted;
    reader->start = 0;
    reader->end = wanted;
    return 0;
}

/// Reads one newline-terminated decimal number from the sparse map.
static int ephoneTarMapReadNumber(EphoneTarMapReader *reader, uint64_t *value) {
    char digits[24];
    size_t count = 0;
    for (;;) {
        if (ephoneTarMapFill(reader) != 0) {
            return -1;
        }
        uint8_t byte = reader->buffer[reader->start++];
        reader->consumed += 1;
        if (byte == '\n') {
            if (count == 0) {
                return -1;
            }
            return ephoneTarParseDecimalText(digits, count, value);
        }
        if (byte < '0' || byte > '9' || count >= sizeof(digits)) {
            return -1;
        }
        digits[count++] = (char)byte;
    }
}

static int ephoneTarMapSkip(EphoneTarMapReader *reader, uint64_t count) {
    uint8_t scratch[512];
    while (count > 0) {
        if (reader->failed) {
            return -1;
        }
        if (reader->start < reader->end) {
            size_t available = reader->end - reader->start;
            size_t take = (size_t)(count < (uint64_t)available ? count : (uint64_t)available);
            reader->start += take;
            reader->consumed += take;
            count -= take;
            continue;
        }
        if (reader->remaining == 0) {
            return -1;
        }
        size_t wanted = (size_t)(count < (uint64_t)reader->remaining ? count : reader->remaining);
        if (wanted > sizeof(scratch)) {
            wanted = sizeof(scratch);
        }
        size_t got = 0;
        if (wanted == 0
            || ephoneTarReadExact(reader->file, scratch, wanted, &got) != 0
            || got != wanted) {
            reader->failed = 1;
            return -1;
        }
        reader->remaining -= wanted;
        reader->consumed += wanted;
        count -= wanted;
    }
    return 0;
}

/// Writes a GNU tar sparse 1.0 member. The first block of the member data
/// holds a newline-separated map: the number of data chunks, then each
/// chunk's offset and length. The chunks follow at the next 512-byte
/// boundary. Holes stay sparse on disk and the file gets its real size.
/// Returns 0 on success and -1 on failure (errorBuffer gets the reason).
static int ephoneTarWriteSparseV1(gzFile file,
                                  FILE *output,
                                  const char *destinationPath,
                                  uint64_t memberSize,
                                  uint64_t realSize,
                                  uint8_t *buffer,
                                  const volatile int *cancelFlag,
                                  char *errorBuffer,
                                  size_t errorBufferSize) {
    // Guest disks are far smaller than 1 TB. This cap keeps a damaged header
    // from asking for an absurd sparse file size.
    if (realSize > (1ull << 40)) {
        ephoneTarSetError(errorBuffer, errorBufferSize,
                          "The archive contains a sparse file with an invalid size.");
        return -1;
    }
    EphoneTarMapReader reader;
    memset(&reader, 0, sizeof(reader));
    reader.file = file;
    reader.remaining = memberSize;

    uint64_t count = 0;
    if (ephoneTarMapReadNumber(&reader, &count) != 0 || count > 1000000 || count > memberSize) {
        ephoneTarSetError(errorBuffer, errorBufferSize,
                          "The archive contains an invalid sparse file map.");
        return -1;
    }
    uint64_t *pairs = NULL;
    if (count > 0) {
        pairs = malloc((size_t)count * 2 * sizeof(uint64_t));
        if (pairs == NULL) {
            ephoneTarSetError(errorBuffer, errorBufferSize,
                              "Out of memory while unpacking the archive.");
            return -1;
        }
    }
    uint64_t totalChunks = 0;
    uint64_t previousEnd = 0;
    int mapOK = 1;
    for (uint64_t index = 0; index < count; index++) {
        uint64_t offset = 0;
        uint64_t length = 0;
        if (ephoneTarMapReadNumber(&reader, &offset) != 0
            || ephoneTarMapReadNumber(&reader, &length) != 0
            || offset < previousEnd
            || offset > realSize
            || length > realSize - offset
            || length > memberSize
            || totalChunks > memberSize - length) {
            mapOK = 0;
            break;
        }
        pairs[index * 2] = offset;
        pairs[index * 2 + 1] = length;
        totalChunks += length;
        previousEnd = offset + length;
    }
    uint64_t mapBytes = 0;
    if (mapOK) {
        uint64_t lineBytes = reader.consumed;
        mapBytes = ((lineBytes + 511) / 512) * 512;
        if (lineBytes > memberSize || mapBytes > memberSize
            || totalChunks > memberSize - mapBytes) {
            mapOK = 0;
        }
    }
    if (!mapOK) {
        free(pairs);
        ephoneTarSetError(errorBuffer, errorBufferSize,
                          "The archive contains an invalid sparse file map.");
        return -1;
    }
    // Skip the map padding to the next 512-byte boundary. Because the reader
    // fills 512-byte blocks from the member start, the buffer is empty here
    // and the packed chunks start in the gzip stream.
    if (ephoneTarMapSkip(&reader, mapBytes - reader.consumed) != 0
        || reader.start != reader.end) {
        free(pairs);
        ephoneTarSetError(errorBuffer, errorBufferSize,
                          "The tar.gz archive is damaged or truncated.");
        return -1;
    }
    if (!ephoneTarHasSpace(destinationPath, totalChunks)) {
        free(pairs);
        ephoneTarSetError(errorBuffer, errorBufferSize,
                          "Not enough free space to unpack the image. Free some space and try again.");
        return -1;
    }
    for (uint64_t index = 0; index < count; index++) {
        uint64_t offset = pairs[index * 2];
        uint64_t length = pairs[index * 2 + 1];
        if (length == 0) {
            continue;
        }
        if (offset > (uint64_t)0x7FFFFFFFFFFFFFFFull
            || fseeko(output, (off_t)offset, SEEK_SET) != 0) {
            free(pairs);
            ephoneTarSetError(errorBuffer, errorBufferSize,
                              "Cannot write the extracted sparse file.");
            return -1;
        }
        if (ephoneTarCopyData(file, output, length, buffer, cancelFlag,
                              errorBuffer, errorBufferSize) != 0) {
            free(pairs);
            return -1;
        }
    }
    free(pairs);
    // Any bytes after the last chunk inside the member are alignment space.
    uint64_t leftover = memberSize - mapBytes - totalChunks;
    if (leftover > 0 && ephoneTarSkip(file, leftover, cancelFlag, errorBuffer, errorBufferSize) != 0) {
        return -1;
    }
    errno = 0;
    if (fflush(output) != 0) {
        ephoneTarSetWriteError(errorBuffer, errorBufferSize, errno,
                               "Cannot write the extracted sparse file");
        return -1;
    }
    errno = 0;
    if (ftruncate(fileno(output), (off_t)realSize) != 0) {
        ephoneTarSetWriteError(errorBuffer, errorBufferSize, errno,
                               "Cannot write the extracted sparse file");
        return -1;
    }
    return 0;
}

int64_t ephone_extract_tar_gz(const char *archivePath,
                              const char *destinationPath,
                              const volatile int *cancelFlag,
                              char *errorBuffer,
                              size_t errorBufferSize) {
    if (errorBuffer != NULL && errorBufferSize > 0) {
        errorBuffer[0] = '\0';
    }
    if (archivePath == NULL || destinationPath == NULL) {
        ephoneTarSetError(errorBuffer, errorBufferSize, "Missing archive or destination path.");
        return -1;
    }

    gzFile file = gzopen(archivePath, "rb");
    if (file == NULL) {
        ephoneTarSetError(errorBuffer, errorBufferSize, "Cannot open the tar.gz archive.");
        return -1;
    }

    if (ephoneTarMakeDirectories(destinationPath) != 0) {
        gzclose(file);
        ephoneTarSetError(errorBuffer, errorBufferSize, "Cannot create the extraction folder.");
        return -1;
    }

    unsigned char *header = malloc(512);
    uint8_t *buffer = malloc(262144);
    if (header == NULL || buffer == NULL) {
        free(header);
        free(buffer);
        gzclose(file);
        ephoneTarSetError(errorBuffer, errorBufferSize, "Out of memory while unpacking the archive.");
        return -1;
    }

    char *pendingLongName = NULL;
    int pendingSparse = 0;
    uint64_t pendingSparseRealSize = 0;
    int64_t fileCount = 0;
    int failed = 0;

    while (!failed) {
        if (ephoneTarCancelled(cancelFlag)) {
            ephoneTarSetError(errorBuffer, errorBufferSize, "Cancelled.");
            failed = 1;
            break;
        }
        size_t got = 0;
        if (ephoneTarReadExact(file, header, 512, &got) != 0) {
            int zlibError = 0;
            const char *message = gzerror(file, &zlibError);
            ephoneTarSetErrorFormat(errorBuffer, errorBufferSize,
                                    "Cannot decompress the tar.gz archive: %s",
                                    message ? message : "zlib error");
            failed = 1;
            break;
        }
        if (got == 0) {
            break;
        }
        if (got != 512) {
            ephoneTarSetError(errorBuffer, errorBufferSize, "The tar.gz archive is damaged or truncated.");
            failed = 1;
            break;
        }
        if (ephoneTarHeaderIsZero(header)) {
            break;
        }
        if (!ephoneTarChecksumOK(header)) {
            ephoneTarSetError(errorBuffer, errorBufferSize, "The tar header checksum is wrong. The archive is damaged.");
            failed = 1;
            break;
        }

        uint64_t size = 0;
        if (ephoneTarParseNumber(header + 124, 12, &size) != 0) {
            ephoneTarSetError(errorBuffer, errorBufferSize, "The tar entry size is not valid.");
            failed = 1;
            break;
        }
        uint64_t padding = (512 - (size % 512)) % 512;
        unsigned char typeFlag = header[156];

        // GNU long name entry: the next data block holds the real name.
        if (typeFlag == 'L') {
            if (size == 0 || size > 4096) {
                ephoneTarSetError(errorBuffer, errorBufferSize, "The tar long name entry is not valid.");
                failed = 1;
                break;
            }
            char *longName = malloc((size_t)size + 1);
            if (longName == NULL) {
                ephoneTarSetError(errorBuffer, errorBufferSize, "Out of memory while unpacking the archive.");
                failed = 1;
                break;
            }
            size_t nameBytes = 0;
            if (ephoneTarReadExact(file, (uint8_t *)longName, (size_t)size, &nameBytes) != 0
                || nameBytes != (size_t)size) {
                free(longName);
                ephoneTarSetError(errorBuffer, errorBufferSize, "The tar.gz archive is damaged or truncated.");
                failed = 1;
                break;
            }
            longName[size] = '\0';
            size_t nameLength = strlen(longName);
            while (nameLength > 0 && (longName[nameLength - 1] == '\n' || longName[nameLength - 1] == '\0')) {
                longName[--nameLength] = '\0';
            }
            free(pendingLongName);
            pendingLongName = longName;
            if (ephoneTarSkip(file, padding, cancelFlag, errorBuffer, errorBufferSize) != 0) {
                failed = 1;
            }
            continue;
        }

        // PAX extended headers: keep path and GNU sparse records, skip
        // global headers.
        if (typeFlag == 'x' || typeFlag == 'g') {
            if (typeFlag == 'x' && size > 0 && size <= 65536) {
                uint8_t *pax = malloc((size_t)size);
                size_t paxBytes = 0;
                if (pax == NULL
                    || ephoneTarReadExact(file, pax, (size_t)size, &paxBytes) != 0
                    || paxBytes != (size_t)size) {
                    free(pax);
                    ephoneTarSetError(errorBuffer, errorBufferSize, "The tar.gz archive is damaged or truncated.");
                    failed = 1;
                    break;
                }
                EphonePaxInfo info;
                int paxStatus = ephoneTarParsePax(pax, (size_t)size, &info);
                free(pax);
                if (paxStatus != 0) {
                    ephoneTarSetError(errorBuffer, errorBufferSize,
                                      paxStatus == -2 ? "Out of memory while unpacking the archive."
                                                      : "The tar.gz archive is damaged or truncated.");
                    failed = 1;
                    break;
                }
                if (info.path != NULL) {
                    free(pendingLongName);
                    pendingLongName = info.path;
                    info.path = NULL;
                }
                if (info.sparseName != NULL) {
                    free(pendingLongName);
                    pendingLongName = info.sparseName;
                    info.sparseName = NULL;
                }
                if (info.sawSparse) {
                    int supported = !info.unsupportedSparse
                        && info.hasSparseMajor && info.sparseMajor == 1
                        && info.hasSparseMinor && info.sparseMinor == 0
                        && info.hasSparseRealSize;
                    if (!supported) {
                        ephoneTarFreePaxInfo(&info);
                        ephoneTarSetError(errorBuffer, errorBufferSize,
                                          "The archive uses an unsupported GNU sparse format.");
                        failed = 1;
                        break;
                    }
                    pendingSparse = 1;
                    pendingSparseRealSize = info.sparseRealSize;
                }
                ephoneTarFreePaxInfo(&info);
            } else if (ephoneTarSkip(file, size, cancelFlag, errorBuffer, errorBufferSize) != 0) {
                failed = 1;
                break;
            }
            if (ephoneTarSkip(file, padding, cancelFlag, errorBuffer, errorBufferSize) != 0) {
                failed = 1;
            }
            continue;
        }

        char name[100];
        char prefix[155];
        ephoneTarCopyField(name, sizeof(name), header, 100);
        ephoneTarCopyField(prefix, sizeof(prefix), header + 345, 155);

        char combined[512];
        const char *archiveName = combined;
        if (pendingLongName != NULL) {
            // Use the full long name: GNU allows 4096 and PAX more, and a
            // fixed 512-byte copy would truncate it to another path.
            archiveName = pendingLongName;
        } else if (prefix[0] != '\0') {
            snprintf(combined, sizeof(combined), "%s/%s", prefix, name);
        } else {
            snprintf(combined, sizeof(combined), "%s", name);
        }

        int sparseEntry = pendingSparse;
        uint64_t sparseRealSize = pendingSparseRealSize;
        pendingSparse = 0;
        pendingSparseRealSize = 0;

        char outputPath[4096];
        if (ephoneTarSafePath(archiveName, destinationPath, outputPath, sizeof(outputPath)) != 0) {
            ephoneTarSetErrorFormat(errorBuffer, errorBufferSize,
                                    "The archive contains an unsafe path: %s", archiveName);
            free(pendingLongName);
            pendingLongName = NULL;
            failed = 1;
            break;
        }
        free(pendingLongName);
        pendingLongName = NULL;

        if (typeFlag == '5') {
            if (ephoneTarMakeDirectories(outputPath) != 0) {
                ephoneTarSetError(errorBuffer, errorBufferSize, "Cannot create an archive folder.");
                failed = 1;
                break;
            }
            if (ephoneTarSkip(file, size + padding, cancelFlag, errorBuffer, errorBufferSize) != 0) {
                failed = 1;
            }
            continue;
        }

        if (typeFlag == '0' || typeFlag == '\0' || typeFlag == '7') {
            if (ephoneTarMakeParents(outputPath) != 0) {
                ephoneTarSetError(errorBuffer, errorBufferSize, "Cannot create an archive folder.");
                failed = 1;
                break;
            }
            if (sparseEntry) {
                errno = 0;
                FILE *output = fopen(outputPath, "wb");
                if (output == NULL) {
                    ephoneTarSetWriteError(errorBuffer, errorBufferSize, errno,
                                           "Cannot write the extracted file");
                    failed = 1;
                    break;
                }
                if (ephoneTarWriteSparseV1(file, output, destinationPath, size, sparseRealSize,
                                           buffer, cancelFlag, errorBuffer, errorBufferSize) != 0) {
                    fclose(output);
                    remove(outputPath);
                    failed = 1;
                    break;
                }
                errno = 0;
                if (fclose(output) != 0) {
                    ephoneTarSetWriteError(errorBuffer, errorBufferSize, errno,
                                           "Cannot close the extracted file");
                    remove(outputPath);
                    failed = 1;
                    break;
                }
                chmod(outputPath, 0644);
                fileCount++;
                if (ephoneTarSkip(file, padding, cancelFlag, errorBuffer, errorBufferSize) != 0) {
                    failed = 1;
                }
                continue;
            }
            if (!ephoneTarHasSpace(destinationPath, size)) {
                ephoneTarSetError(errorBuffer, errorBufferSize,
                                  "Not enough free space to unpack the image. Free some space and try again.");
                failed = 1;
                break;
            }
            errno = 0;
            FILE *output = fopen(outputPath, "wb");
            if (output == NULL) {
                ephoneTarSetWriteError(errorBuffer, errorBufferSize, errno,
                                       "Cannot write the extracted file");
                failed = 1;
                break;
            }
            if (ephoneTarCopyData(file, output, size, buffer, cancelFlag,
                                  errorBuffer, errorBufferSize) != 0) {
                failed = 1;
            }
            errno = 0;
            if (fclose(output) != 0 && !failed) {
                ephoneTarSetWriteError(errorBuffer, errorBufferSize, errno,
                                       "Cannot close the extracted file");
                failed = 1;
            }
            if (failed) {
                remove(outputPath);
                break;
            }
            chmod(outputPath, 0644);
            fileCount++;
            if (ephoneTarSkip(file, padding, cancelFlag, errorBuffer, errorBufferSize) != 0) {
                failed = 1;
            }
            continue;
        }

        // Links and other special entries are skipped; the images we need are
        // regular files.
        if (ephoneTarSkip(file, size + padding, cancelFlag, errorBuffer, errorBufferSize) != 0) {
            failed = 1;
        }
    }

    // Drain the rest of the gzip stream so zlib checks the CRC and trailer.
    if (!failed) {
        for (;;) {
            if (ephoneTarCancelled(cancelFlag)) {
                ephoneTarSetError(errorBuffer, errorBufferSize, "Cancelled.");
                failed = 1;
                break;
            }
            int drained = gzread(file, buffer, 262144);
            if (drained < 0) {
                int zlibError = 0;
                const char *message = gzerror(file, &zlibError);
                ephoneTarSetErrorFormat(errorBuffer, errorBufferSize,
                                        "Cannot decompress the tar.gz archive: %s",
                                        message ? message : "zlib error");
                failed = 1;
                break;
            }
            if (drained == 0) {
                break;
            }
        }
    }

    free(pendingLongName);
    free(header);
    free(buffer);
    int closeStatus = gzclose(file);
    if (!failed && closeStatus != Z_OK) {
        ephoneTarSetError(errorBuffer, errorBufferSize,
                          "The gzip checksum or trailer is wrong. The archive is damaged.");
        failed = 1;
    }

    if (failed) {
        return -1;
    }
    if (fileCount == 0) {
        ephoneTarSetError(errorBuffer, errorBufferSize, "The tar.gz archive has no files.");
        return -1;
    }
    return fileCount;
}
