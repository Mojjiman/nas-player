// libsmb2 is a part of MobileVLCKit, which ships no headers for it. These are the few declarations needed
// here, copied from include/smb2/libsmb2.h of libsmb2 6.1, the version in VLC 3.0.24 (contrib/src/smb2).
// Compare them again when MobileVLCKit changes; the build stops until the next line names the new version.
// Checked against MobileVLCKit 3.7.5-a213fd11-6de05adc
#include <stddef.h>
#include <stdint.h>

struct smb2_context;
struct smb2fh;
struct smb2dir;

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

struct smb2dirent {
    const char *name;
    struct smb2_stat_64 st;
};

// The framework holds only what VLC itself uses, so the calls that wait for their answer are missing.
typedef void (*smb2_command_cb)(struct smb2_context *smb2, int status, void *command_data, void *cb_data);

struct smb2_context *smb2_init_context(void);
void smb2_destroy_context(struct smb2_context *smb2);
void smb2_set_security_mode(struct smb2_context *smb2, uint16_t security_mode);
void smb2_set_password(struct smb2_context *smb2, const char *password);
void smb2_set_domain(struct smb2_context *smb2, const char *domain);

const int *smb2_get_fds(struct smb2_context *smb2, size_t *fd_count, int *timeout);
int smb2_which_events(struct smb2_context *smb2);
int smb2_service_fd(struct smb2_context *smb2, int fd, int revents);

int smb2_connect_share_async(struct smb2_context *smb2, const char *server, const char *share, const char *user,
                             smb2_command_cb cb, void *cb_data);
int smb2_open_async(struct smb2_context *smb2, const char *path, int flags, smb2_command_cb cb, void *cb_data);
int smb2_fstat_async(struct smb2_context *smb2, struct smb2fh *fh, struct smb2_stat_64 *st,
                     smb2_command_cb cb, void *cb_data);
int smb2_pread_async(struct smb2_context *smb2, struct smb2fh *fh, uint8_t *buf, uint32_t count, uint64_t offset,
                     smb2_command_cb cb, void *cb_data);
int smb2_pwrite_async(struct smb2_context *smb2, struct smb2fh *fh, const uint8_t *buf, uint32_t count,
                      uint64_t offset, smb2_command_cb cb, void *cb_data);
int smb2_close_async(struct smb2_context *smb2, struct smb2fh *fh, smb2_command_cb cb, void *cb_data);
int smb2_mkdir_async(struct smb2_context *smb2, const char *path, smb2_command_cb cb, void *cb_data);
int smb2_opendir_async(struct smb2_context *smb2, const char *path, smb2_command_cb cb, void *cb_data);
struct smb2dirent *smb2_readdir(struct smb2_context *smb2, struct smb2dir *smb2dir);
void smb2_closedir(struct smb2_context *smb2, struct smb2dir *smb2dir);

// VLCKit's own `stop` does not wait, and letting go of a player that is still stopping waits on whichever thread
// lets go. This one, from libvlc.h of VLC 3.0.24, waits until everything is closed.
void libvlc_media_player_stop(void *player);
