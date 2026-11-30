/* Thin libfuse3 shim: the FUSE callbacks forward to Nim (fusefs.nim) through simple C signatures,
   so the Nim side never has to mirror libfuse's struct layouts. */
#define FUSE_USE_VERSION 31
#include <fuse3/fuse.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/statvfs.h>

extern int od_getattr(const char*, long long*);
extern int od_readdir_open(const char*);
extern const char* od_readdir_name(int idx, int* isdir);
extern int od_open(const char*, int flags, long long* fh);
extern int od_create(const char*, int mode, long long* fh);
extern int od_read(long long fh, char* buf, long size, long long off);
extern int od_write(long long fh, const char* buf, long size, long long off);
extern int od_release(long long fh);
extern int od_flush(long long fh);
extern int od_truncate(const char*, long long size);
extern int od_unlink(const char*);
extern int od_rmdir(const char*);
extern int od_mkdir(const char*, int mode);
extern int od_rename(const char*, const char*);
extern int od_utimens(const char*, long long mtime_ns);
extern int od_chmod(const char*, int mode);
extern int od_readlink(const char*, char*, unsigned long);

static int s_getattr(const char* p, struct stat* st, struct fuse_file_info* fi) {
  long long o[4]; int r = od_getattr(p, o); if (r) return r;
  memset(st, 0, sizeof *st);
  st->st_mode = (mode_t)o[0]; st->st_size = o[1]; st->st_nlink = (nlink_t)o[3];
  st->st_mtim.tv_sec = o[2] / 1000000000LL; st->st_mtim.tv_nsec = o[2] % 1000000000LL;
  st->st_atim = st->st_mtim; st->st_ctim = st->st_mtim;
  st->st_uid = getuid(); st->st_gid = getgid(); st->st_blksize = 4096; st->st_blocks = (o[1] + 511) / 512;
  return 0;
}
static int s_readdir(const char* p, void* buf, fuse_fill_dir_t fill, off_t off, struct fuse_file_info* fi, enum fuse_readdir_flags fl) {
  int n = od_readdir_open(p); if (n < 0) return n;
  fill(buf, ".", NULL, 0, 0); fill(buf, "..", NULL, 0, 0);
  for (int i = 0; i < n; i++) { int isdir = 0; const char* nm = od_readdir_name(i, &isdir);
    struct stat st; memset(&st, 0, sizeof st); st.st_mode = isdir ? S_IFDIR : S_IFREG; fill(buf, nm, &st, 0, 0); }
  return 0;
}
static int s_open(const char* p, struct fuse_file_info* fi) { long long fh = 0; int r = od_open(p, fi->flags, &fh); if (r) return r; fi->fh = (uint64_t)fh; fi->direct_io = 0; return 0; }
static int s_create(const char* p, mode_t m, struct fuse_file_info* fi) { long long fh = 0; int r = od_create(p, (int)m, &fh); if (r) return r; fi->fh = (uint64_t)fh; return 0; }
static int s_read(const char* p, char* b, size_t sz, off_t off, struct fuse_file_info* fi) { return od_read((long long)fi->fh, b, (long)sz, off); }
static int s_write(const char* p, const char* b, size_t sz, off_t off, struct fuse_file_info* fi) { return od_write((long long)fi->fh, b, (long)sz, off); }
static int s_release(const char* p, struct fuse_file_info* fi) { return od_release((long long)fi->fh); }
static int s_flush(const char* p, struct fuse_file_info* fi) { return od_flush((long long)fi->fh); }
static int s_fsync(const char* p, int ds, struct fuse_file_info* fi) { return od_flush((long long)fi->fh); }
static int s_truncate(const char* p, off_t sz, struct fuse_file_info* fi) { return od_truncate(p, sz); }
static int s_unlink(const char* p) { return od_unlink(p); }
static int s_rmdir(const char* p) { return od_rmdir(p); }
static int s_mkdir(const char* p, mode_t m) { return od_mkdir(p, (int)m); }
static int s_rename(const char* a, const char* b, unsigned int fl) { return od_rename(a, b); }
static int s_utimens(const char* p, const struct timespec ts[2], struct fuse_file_info* fi) {
  if (ts[1].tv_nsec == UTIME_OMIT) return 0;
  long long ns = ts[1].tv_nsec == UTIME_NOW ? 0 : (long long)ts[1].tv_sec * 1000000000LL + ts[1].tv_nsec;
  return od_utimens(p, ns);
}
static int s_chmod(const char* p, mode_t m, struct fuse_file_info* fi) { return od_chmod(p, (int)m); }
static int s_chown(const char* p, uid_t u, gid_t g, struct fuse_file_info* fi) { return 0; }
static int s_readlink(const char* p, char* b, size_t sz) { return od_readlink(p, b, sz); }
static int s_statfs(const char* p, struct statvfs* v) {
  memset(v, 0, sizeof *v); v->f_bsize = 4096; v->f_frsize = 4096; v->f_blocks = 1ULL << 28; v->f_bfree = v->f_bavail = 1ULL << 27; v->f_namemax = 255; return 0;
}

static struct fuse_operations ops = {
  .getattr = s_getattr, .readdir = s_readdir, .open = s_open, .create = s_create, .read = s_read, .write = s_write,
  .release = s_release, .flush = s_flush, .fsync = s_fsync, .truncate = s_truncate, .unlink = s_unlink, .rmdir = s_rmdir,
  .mkdir = s_mkdir, .rename = s_rename, .utimens = s_utimens, .chmod = s_chmod, .chown = s_chown, .readlink = s_readlink, .statfs = s_statfs,
};

int od_fuse_main(int argc, char** argv) { return fuse_main(argc, argv, &ops, NULL); }
