#ifndef LIBNPFSM_H
#define LIBNPFSM_H

#include <stdint.h>
#include "../../modules/uapi/npfsm.h"

#ifdef __cplusplus
extern "C" {
#endif

int  npfsm_open(const char *path);
void npfsm_close(int fd);

int  npfsm_arm(int fd, const struct npfsm_arm *a);
int  npfsm_disarm(int fd);
int  npfsm_set_perm(int fd, const struct npfsm_perm *perms, uint32_t n);
int  npfsm_cmd(int fd, const struct npfsm_cmd *c);
int  npfsm_pmc_read(int fd, uint32_t vcpu_id, uint64_t *count_out);

int  npfsm_read_event(int fd, struct npfsm_event *ev);

#ifdef __cplusplus
}
#endif

#endif
