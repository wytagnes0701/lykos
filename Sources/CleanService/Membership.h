#include <membership.h>
#include <grp.h>
static inline int cleanAdmin(uid_t uid) {
    uuid_t user, group;
    int member = 0;
    char buffer[16384];
    struct group entry, *admin = NULL;
    if (getgrnam_r("admin", &entry, buffer, sizeof(buffer), &admin)) return 0;
    return admin && !mbr_gid_to_uuid(admin->gr_gid, group) &&
        !mbr_uid_to_uuid(uid, user) && !mbr_check_membership(user, group, &member) && member == 1;
}
