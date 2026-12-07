#include "npfsm.h"

#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int err(void) { return -errno; }

int npfsm_open(const char *path)
{
	int fd = open(path ? path : NPFSM_DEVICE, O_RDWR | O_CLOEXEC);

	return fd < 0 ? err() : fd;
}

void npfsm_close(int fd)
{
	if (fd >= 0)
		close(fd);
}

int npfsm_arm(int fd, const struct npfsm_arm *a)
{
	return ioctl(fd, NPFSM_IOC_ARM, a) ? err() : 0;
}

int npfsm_disarm(int fd)
{
	return ioctl(fd, NPFSM_IOC_DISARM) ? err() : 0;
}

int npfsm_set_perm(int fd, const struct npfsm_perm *perms, uint32_t n)
{
	struct npfsm_perm_batch b = {
		.n = n,
		.perms = (uint64_t)(uintptr_t)perms,
	};
	int r = ioctl(fd, NPFSM_IOC_SET_PERM, &b);

	return r < 0 ? err() : r;
}

int npfsm_cmd(int fd, const struct npfsm_cmd *c)
{
	return ioctl(fd, NPFSM_IOC_CMD, c) ? err() : 0;
}

int npfsm_pmc_read(int fd, uint32_t vcpu_id, uint64_t *count_out)
{
	struct npfsm_pmc p = { .vcpu_id = vcpu_id };

	if (ioctl(fd, NPFSM_IOC_PMC_READ, &p))
		return err();
	if (count_out)
		*count_out = p.count;
	return 0;
}

int npfsm_read_event(int fd, struct npfsm_event *ev)
{
	ssize_t r = read(fd, ev, sizeof(*ev));

	if (r == 0)
		return 1;
	if (r < 0)
		return err();
	return r == (ssize_t)sizeof(*ev) ? 0 : -EIO;
}
