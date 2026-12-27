#pragma once
#include <sys/types.h>
#include <stdint.h>
#include <xlocale.h>

// The macOS SDK exports libarchive.tbd without its C headers. Declare only
// the public reader ABI used here (libarchive/archive.h and archive_entry.h).
struct archive;
struct archive_entry;

enum { ARCHIVE_OK = 0, ARCHIVE_EOF = 1 };
struct archive *archive_read_new(void);
int archive_read_support_format_7zip(struct archive *);
int archive_read_support_format_rar(struct archive *);
int archive_read_support_format_rar5(struct archive *);
int archive_read_support_format_zip_seekable(struct archive *);
int archive_read_set_format_option(struct archive *, const char *, const char *, const char *);
int archive_read_add_passphrase(struct archive *, const char *);
const char *archive_error_string(struct archive *);
int archive_read_open_fd(struct archive *, int, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
int archive_read_data_block(struct archive *, const void **, size_t *, int64_t *);
int archive_read_has_encrypted_entries(struct archive *);
int archive_read_free(struct archive *);

const char *archive_entry_pathname_utf8(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);
const char *archive_entry_symlink(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
int archive_entry_size_is_set(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
