// libsmb2 is a part of MobileVLCKit, which ships no headers for it. These are the few declarations needed
// here, copied from include/smb2/libsmb2.h of libsmb2 6.1, the version in VLC 3.0.24 (contrib/src/smb2).
// Compare them again when MobileVLCKit changes.
#include <stdint.h>

struct smb2_context;
struct smb2fh;

struct smb2_stat_64 {
    uint32_t smb2_type;
    uint32_t smb2_nlink;
    uint64_t smb2_ino;
    uint64_t smb2_size;
    uint64_t smb2_atime;
    uint64_t smb2_atime_nsec;
    uint64_t smb2_mtime;
    uint64_t smb2_mtime_nsec;
    uint64_t smb2_ctime;
    uint64_t smb2_ctime_nsec;
    uint64_t smb2_btime;
    uint64_t smb2_btime_nsec;
};

struct smb2_context *smb2_init_context(void);
void smb2_destroy_context(struct smb2_context *smb2);
void smb2_set_timeout(struct smb2_context *smb2, int seconds);
void smb2_set_security_mode(struct smb2_context *smb2, uint16_t security_mode);
void smb2_set_password(struct smb2_context *smb2, const char *password);
void smb2_set_domain(struct smb2_context *smb2, const char *domain);
int smb2_connect_share(struct smb2_context *smb2, const char *server, const char *share, const char *user);
struct smb2fh *smb2_open(struct smb2_context *smb2, const char *path, int flags);
int smb2_fstat(struct smb2_context *smb2, struct smb2fh *fh, struct smb2_stat_64 *st);
int smb2_pread(struct smb2_context *smb2, struct smb2fh *fh, uint8_t *buf, uint32_t count, uint64_t offset);
