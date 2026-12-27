/* Worker-owned, non-secret development identity metadata. Neither HOME nor
 * the mission environment determines which account is being inspected. */
#include <pwd.h>

LEAN_EXPORT lean_obj_res orb_node_coding_home(lean_obj_arg w) {
    (void)w;
    uid_t uid = geteuid();
    struct passwd pw, *found = NULL;
    char buf[16384];
    if (uid == 0 || getpwuid_r(uid, &pw, buf, sizeof(buf), &found) != 0 || !found ||
        (strcmp(pw.pw_name, "sandboxed-node") && strcmp(pw.pw_name, "spark-admin")) ||
        !pw.pw_dir || pw.pw_dir[0] != '/' || !pw.pw_dir[1])
        return lean_io_result_mk_ok(lean_mk_string(""));
    return lean_io_result_mk_ok(lean_mk_string(pw.pw_dir));
}

/* Fail closed on FIFOs, symlinks, non-private metadata and short reads.
 * current/ is an intentional symlink to the atomically selected generation. */
LEAN_EXPORT lean_obj_res orb_node_identity_metadata(b_lean_obj_arg path, lean_obj_arg w) {
    (void)w;
    int fd = open(lean_string_cstr(path), O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW | O_NOCTTY);
    struct stat st;
    if (fd >= 0) {
        if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_uid == geteuid() &&
            !(st.st_mode & 0077) && st.st_size > 0 && st.st_size <= 4096) {
            lean_object *bytes = lean_alloc_sarray(1, 0, (size_t)st.st_size);
            ssize_t n = read(fd, lean_sarray_cptr(bytes), (size_t)st.st_size);
            close(fd);
            if (n == st.st_size) {
                lean_sarray_set_size(bytes, (size_t)n);
                return lean_io_result_mk_ok(bytes);
            }
            lean_dec(bytes);
        } else {
            close(fd);
        }
    }
    return lean_io_result_mk_ok(lean_alloc_sarray(1, 0, 0));
}
