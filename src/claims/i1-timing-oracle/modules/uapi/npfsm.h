#ifndef _UAPI_NPFSM_H
#define _UAPI_NPFSM_H

#include <linux/types.h>
#include <linux/ioctl.h>

#define NPFSM_DEVICE		"/dev/npfsm"
#define NPFSM_IOC_MAGIC		'N'
#define NPFSM_MAX_VCPUS		8

#define NPFSM_PERM_NP		0x1u

#define NPFSM_ARM_CAPTURE_RIP	0x1u

#define NPFSM_ACT_RESUME	0u
#define NPFSM_ACT_HOLD		1u

#define NPFSM_PMC_RESET		0x1u
#define NPFSM_PMC_START		0x2u
#define NPFSM_PMC_STOP		0x4u

#define NPFSM_CMD_NP_R_EXCEPT	0x1u

struct npfsm_perm {
	__u64 gfn;
	__u32 mask;
	__u32 __pad;
};

struct npfsm_arm {
	__u32 pid;
	__u32 vcpu_count;
	__u64 r_base_gfn;
	__u32 r_count;
	__u32 watchdog_ms;
	__u32 pmc_enable;
	__u32 flags;
	__u64 alpha_gfn;
	__u64 beta_gfn;
};

struct npfsm_event {
	__u64 seq;
	__u64 gfn;
	__u64 error_code;
	__u64 vmsa_gpa;
	__u64 pmc_count;
	__u64 rip;
	__u32 vcpu_id;
	__u32 __pad;
};

struct npfsm_perm_batch {
	__u32 n;
	__u32 __pad;
	__u64 perms;
};

struct npfsm_cmd {
	__u32 vcpu_id;
	__u32 action;
	__u32 pmc_op;
	__u32 flags;
	__u64 keep_gfn;
	__u32 n_perms;
	__u32 __pad;
	__u64 perms;
};

struct npfsm_pmc {
	__u32 vcpu_id;
	__u32 __pad;
	__u64 count;
};

#define NPFSM_IOC_ARM		_IOW(NPFSM_IOC_MAGIC, 1, struct npfsm_arm)
#define NPFSM_IOC_DISARM	_IO(NPFSM_IOC_MAGIC,  2)
#define NPFSM_IOC_SET_PERM	_IOW(NPFSM_IOC_MAGIC, 3, struct npfsm_perm_batch)
#define NPFSM_IOC_CMD		_IOW(NPFSM_IOC_MAGIC, 4, struct npfsm_cmd)
#define NPFSM_IOC_PMC_READ	_IOWR(NPFSM_IOC_MAGIC, 5, struct npfsm_pmc)

#endif
